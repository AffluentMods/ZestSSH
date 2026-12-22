/// The Python 3 runtime of scripts (6.0 plan item A3): `__py`, the values, the builtins and the modules a
/// transpiled script (python_transpiler.dart) runs on, in the engine beside `crt` and `zest`.
///
/// It gives what CPython 3.12 gives, or it refuses: an argument, an attribute, a format or a pattern it does
/// not know is an error that says so, never a guess.
///
/// `open()` and `os` go only through the `fso.*` calls the host checks ([ScriptFileGrant]); `time.sleep` is
/// `crt.sleep`, so that Stop and the time limit end it.
String pythonRuntimeLayer() => _kPythonRuntimeJs;

const _kPythonRuntimeJs = r'''
(function() {
  const __sync = __zestCallSync;
  const __callHost = (name, args) => __sync(name, __stringify(args || {}));
  const isArr = Array.isArray;
  // (Deep enough that an error found far inside the runtime still names the script's own line.)
  Error.stackTraceLimit = 100;
  const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
  const MAXSAFE = 9007199254740991;

  // ---- The kinds of value. An int is a JavaScript number (a whole one, always) or a bigint, text is a
  // string, a list an array, None null; the rest are the classes here. ----

  class Py {}
  class PyClass extends Py {
    constructor(name, base) {
      super();
      this.name = name;
      this.base = base || null;
      this.d = new Map();
      this.exc = !!(base && base.exc);
      this.user = false;
      this.make = null;
      this.lacks = null;
    }
  }
  class PyObject extends Py {
    constructor(cls) { super(); this.cls = cls; this.d = new Map(); }
  }
  class PyExc extends Error {
    constructor(cls, args) {
      super('');
      this.cls = cls;
      this.d = new Map();
      this.args = args;
      this.name = cls.name;
    }
  }
  class PyFloat extends Py {
    constructor(v) { super(); this.v = v; }
    valueOf() { return this.v; }
    toJSON() { return this.v; }
  }
  class PyTuple extends Array {
    static get [Symbol.species]() { return Array; }
  }
  // (A list only this call has: it becomes the tuple.)
  const mkTuple = (fresh) => Object.setPrototypeOf(fresh, PyTuple.prototype);
  const flt = (v) => new PyFloat(v);
  class BoundMethod extends Py {
    constructor(fn, self) { super(); this.fn = fn; this.self = self; }
  }
  class ForeignFn extends Py {
    constructor(of, fn, name) { super(); this.of = of; this.fn = fn; this.name = name; }
  }
  class PyProp extends Py {
    constructor(get, set) { super(); this.get = get; this.set = set; }
  }
  class PyStatic extends Py { constructor(fn) { super(); this.fn = fn; } }
  class PyClassMethod extends Py { constructor(fn) { super(); this.fn = fn; } }
  class PySuper extends Py { constructor(cls, self) { super(); this.cls = cls; this.self = self; } }
  // What goes over something once: zip, map, filter, enumerate, reversed, a generator expression, iter().
  class PyIter extends Py {
    constructor(kind, it) { super(); this.kind = kind; this.it = it; }
    [Symbol.iterator]() { return { next: () => this.it.next() }; }
  }
  class PyRange extends Py {
    constructor(start, stop, step) {
      super();
      this.start = start; this.stop = stop; this.step = step;
      this.length = step > 0 ? Math.max(0, Math.ceil((stop - start) / step)) : Math.max(0, Math.ceil((start - stop) / -step));
    }
    *[Symbol.iterator]() { for (let i = 0; i < this.length; i++) yield this.start + i * this.step; }
  }
  class PyModule extends Py { constructor(name, d) { super(); this.name = name; this.d = d; } }

  let ids = 0;
  const idOf = new WeakMap();
  function identity(x) {
    if (!idOf.has(x)) idOf.set(x, ++ids);
    return idOf.get(x);
  }
  // Two keys that are equal in Python are one text here: 1, 1.0 and True are.
  function keyOf(k) {
    switch (typeof k) {
      case 'string': return 's:' + k;
      case 'number': return 'n:' + (k === 0 ? '0' : String(k));
      case 'bigint': return 'n:' + k;
      case 'boolean': return k ? 'n:1' : 'n:0';
      case 'function': return 'i:' + identity(k);
    }
    if (k === null) return 'none';
    if (k instanceof PyFloat) return 'n:' + (Number.isInteger(k.v) ? BigInt(k.v) : k.v);
    if (k instanceof PyTuple) return '(' + Array.from(k, (x) => { const t = keyOf(x); return t.length + ':' + t; }).join('') + ')';
    if (k instanceof PyDate) return 'd:' + k.t.name + k.us;
    if (k instanceof PyDelta) return 'td:' + k.us;
    if (k instanceof PyObject || k instanceof PyExc) {
      if (lookup(k.cls, '__eq__')) throw err('TypeError', "unhashable type: '" + k.cls.name + "'");
      return 'i:' + identity(k);
    }
    if (k instanceof PyClass || k instanceof PyRange || k instanceof BoundMethod || k instanceof PyMatch || k instanceof PyPattern) return 'i:' + identity(k);
    throw err('TypeError', "unhashable type: '" + typeName(k) + "'");
  }
  class PyDict extends Py {
    constructor(pairs) {
      super();
      this.map = new Map();
      if (pairs) for (const p of pairs) this.set(p[0], p[1]);
    }
    get size() { return this.map.size; }
    has(k) { return this.map.has(keyOf(k)); }
    find(k) { const e = this.map.get(keyOf(k)); return e === undefined ? undefined : e[1]; }
    set(k, v) {
      const key = keyOf(k);
      const e = this.map.get(key);
      if (e) e[1] = v; else this.map.set(key, [k, v]);
    }
    take(k) {
      const key = keyOf(k);
      const e = this.map.get(key);
      if (!e) return undefined;
      this.map.delete(key);
      return e[1];
    }
  }
  class PyView extends Py {
    constructor(of, kind) { super(); this.of = of; this.kind = kind; }
    get size() { return this.of.size; }
    *[Symbol.iterator]() {
      const n = this.of.size;
      for (const e of this.of.map.values()) {
        yield this.kind === 'keys' ? e[0] : this.kind === 'values' ? e[1] : mkTuple([e[0], e[1]]);
        if (this.of.size !== n) throw err('RuntimeError', 'dictionary changed size during iteration');
      }
    }
  }
  class PySet extends Py {
    constructor(items) {
      super();
      this.map = new Map();
      if (items) for (const x of items) this.add(x);
    }
    get size() { return this.map.size; }
    add(x) { const k = keyOf(x); if (!this.map.has(k)) this.map.set(k, x); }
    has(x) { return this.map.has(keyOf(x)); }
    drop(x) { return this.map.delete(keyOf(x)); }
    *[Symbol.iterator]() {
      const n = this.map.size;
      for (const x of this.map.values()) {
        yield x;
        if (this.map.size !== n) throw err('RuntimeError', 'Set changed size during iteration');
      }
    }
  }

  const isList = (x) => isArr(x) && !(x instanceof PyTuple);
  const isInt = (x) => typeof x === 'number' || typeof x === 'bigint' || typeof x === 'boolean';
  const isNum = (x) => isInt(x) || x instanceof PyFloat;
  const isFn = (x) => typeof x === 'function' && own(x, '__sig');
  const raw = (x) => (typeof x === 'boolean' ? (x ? 1 : 0) : x instanceof PyFloat ? x.v : x);
  const big = (x) => BigInt(raw(x));
  const small = (b) => (b >= -9007199254740991n && b <= 9007199254740991n ? Number(b) : b);
  function dbl(x) {
    const v = raw(x);
    if (typeof v !== 'bigint') return v;
    const n = Number(v);
    if (!Number.isFinite(n)) throw err('OverflowError', 'int too large to convert to float');
    return n;
  }

  // ---- Classes ----

  const T = {};
  function type(name, base) { const t = new PyClass(name, base === undefined ? T.object : base); T[name] = t; return t; }
  type('object', null);
  for (const n of ['int', 'float', 'str', 'list', 'tuple', 'dict', 'set', 'NoneType', 'function', 'type', 'range', 'module', 'super', 'staticmethod', 'classmethod', 'property']) type(n);
  type('bool', T.int);
  const METHOD = new PyClass('method', T.object);
  const X = {};
  function exception(name, base) {
    const c = new PyClass(name, base || null);
    c.exc = true;
    X[name] = c;
    return c;
  }
  exception('BaseException');
  X.BaseException.base = T.object;
  for (const [base, names] of [
    ['BaseException', ['SystemExit', 'KeyboardInterrupt', 'Exception']],
    ['Exception', ['LookupError', 'ArithmeticError', 'ValueError', 'TypeError', 'RuntimeError', 'OSError', 'EOFError', 'AttributeError', 'NameError', 'StopIteration', 'AssertionError', 'ImportError', 'SyntaxError', 'Warning', 'ScriptError']],
    ['LookupError', ['KeyError', 'IndexError']],
    ['ArithmeticError', ['ZeroDivisionError', 'OverflowError']],
    ['RuntimeError', ['RecursionError', 'NotImplementedError']],
    ['OSError', ['FileNotFoundError', 'FileExistsError', 'PermissionError', 'TimeoutError', 'ConnectionError', 'UnsupportedOperation']],
    ['NameError', ['UnboundLocalError']],
    ['ImportError', ['ModuleNotFoundError']],
    ['ValueError', ['UnicodeError', 'JSONDecodeError']],
    ['UnicodeError', ['UnicodeDecodeError', 'UnicodeEncodeError']],
  ]) for (const n of names) exception(n, X[base]);

  function err(name, message) {
    const e = new PyExc(X[name], message === undefined ? [] : [message]);
    e.message = message === undefined ? '' : String(message);
    return e;
  }
  const refused = (message) => __zestError('not_supported', message);

  function typeOf(x) {
    switch (typeof x) {
      case 'string': return T.str;
      case 'number': case 'bigint': return T.int;
      case 'boolean': return T.bool;
      case 'function': return own(x, '__sig') ? T.function : null;
      case 'undefined': return T.NoneType;
    }
    if (x === null) return T.NoneType;
    if (isArr(x)) return x instanceof PyTuple ? T.tuple : T.list;
    if (x instanceof PyExc) return x.cls;
    if (!(x instanceof Py)) return null;
    if (x instanceof PyObject) return x.cls;
    return x instanceof PyIter && !own(x, 't') ? iterType(x.kind) : x.t;
  }
  const iterTypes = new Map();
  function iterType(kind) {
    if (!iterTypes.has(kind)) iterTypes.set(kind, new PyClass(kind, T.object));
    return iterTypes.get(kind);
  }
  const typeName = (x) => { const t = typeOf(x); return t ? t.name : 'object'; };
  const kindOf = (C, t) => { C.prototype.t = t; };
  kindOf(PyClass, T.type);
  kindOf(PyFloat, T.float);
  kindOf(PyDict, T.dict);
  kindOf(PySet, T.set);
  kindOf(PyRange, T.range);
  kindOf(PyModule, T.module);
  kindOf(BoundMethod, METHOD);
  kindOf(ForeignFn, METHOD);
  kindOf(PySuper, T.super);
  kindOf(PyStatic, T.staticmethod);
  kindOf(PyClassMethod, T.classmethod);
  kindOf(PyProp, T.property);
  Object.defineProperty(PyView.prototype, 't', { get() { return viewTypes[this.kind]; } });
  const viewTypes = { keys: new PyClass('dict_keys', T.object), values: new PyClass('dict_values', T.object), items: new PyClass('dict_items', T.object) };

  function lookup(cls, name) {
    for (let c = cls; c; c = c.base) {
      const v = c.d.get(name);
      if (v !== undefined) return v;
    }
    return undefined;
  }
  function isSub(c, base) {
    for (; c; c = c.base) if (c === base) return true;
    return false;
  }
  // A method a class of the script's own defines (or an exception's own).
  const special = (x, name) => (x instanceof PyObject || x instanceof PyExc ? lookup(x.cls, name) : undefined);

  // ---- Functions and calls ----

  // The parameters of a builtin, written as Python writes them ('?': not given).
  function parseSig(text) {
    const s = { n: [], po: 0, d: [], star: null, k: [], kd: [], kk: null };
    let only = false;
    if (text) {
      for (const part of text.split(',')) {
        const p = part.trim();
        if (p === '/') s.po = s.n.length;
        else if (p === '*') only = true;
        else if (p.startsWith('**')) s.kk = p.slice(2);
        else if (p.startsWith('*')) { s.star = p.slice(1); only = true; }
        else {
          const eq = p.indexOf('=');
          const name = eq < 0 ? p : p.slice(0, eq);
          let v;
          if (eq >= 0) {
            const t = p.slice(eq + 1);
            v = t === 'None' ? null : t === 'True' ? true : t === 'False' ? false : t === '?' ? undefined : t[0] === "'" ? t.slice(1, -1) : Number(t);
          }
          if (only) { s.k.push(name); s.kd.push(eq < 0 ? NEEDED : v); }
          else { s.n.push(name); if (eq >= 0) s.d.push(v); }
        }
      }
    }
    return s;
  }
  const NEEDED = Symbol('needed');
  function bf(name, sig, impl) {
    const f = function(...args) { return invoke(f, args); };
    f.__sig = sig;
    f.impl = impl;
    f.pyName = name;
    return f;
  }
  function def(name, n, po, d, star, k, kd, kk, impl) {
    const f = function(...args) { return invoke(f, args); };
    f.__sig = { n, po, d, star, k, kd: kd.map((v) => (v === undefined ? NEEDED : v)), kk };
    f.impl = impl;
    f.pyName = name;
    f.d = new Map();
    return f;
  }
  const quoted = (names) => (names.length < 2 ? names.join('') : names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1]);
  function bind(f, args, kw) {
    let s = f.__sig;
    if (typeof s === 'string') s = f.__sig = parseSig(s);
    const np = s.n.length;
    if (!kw && args.length === np && s.star === null && s.k.length === 0 && s.kk === null) return args;
    const fail = (m) => err('TypeError', f.pyName + '() ' + m);
    if (args.length > np && s.star === null) {
      const least = np - s.d.length;
      throw fail('takes ' + (s.d.length ? 'from ' + least + ' to ' + np : np) + ' positional argument' + (np === 1 && !s.d.length ? '' : 's') + ' but ' + args.length + ' ' + (args.length === 1 ? 'was' : 'were') + ' given');
    }
    const named = new Map();
    if (kw) for (const [k, v] of kw) {
      if (named.has(k)) throw fail("got multiple values for keyword argument '" + k + "'");
      named.set(k, v);
    }
    const out = args.slice(0, np);
    const missing = [];
    for (let i = 0; i < np; i++) {
      const name = s.n[i];
      const has = i >= s.po && named.has(name);
      if (i < args.length) {
        if (has) throw fail("got multiple values for argument '" + name + "'");
        continue;
      }
      const at = i - (np - s.d.length);
      if (has) { out.push(named.get(name)); named.delete(name); }
      else if (at >= 0) out.push(s.d[at]);
      else { missing.push("'" + name + "'"); out.push(undefined); }
    }
    const only = [];
    for (let i = 0; i < s.k.length; i++) {
      const name = s.k[i];
      if (named.has(name)) { only.push(named.get(name)); named.delete(name); }
      else if (s.kd[i] === NEEDED) throw fail("missing 1 required keyword-only argument: '" + name + "'");
      else only.push(s.kd[i]);
    }
    if (named.size && s.kk === null) throw fail("got an unexpected keyword argument '" + named.keys().next().value + "'");
    if (missing.length) throw fail('missing ' + missing.length + ' required positional argument' + (missing.length > 1 ? 's' : '') + ': ' + quoted(missing));
    if (s.star !== null) out.push(mkTuple(args.slice(np)));
    for (const v of only) out.push(v);
    if (s.kk !== null) out.push(new PyDict(named));
    return out;
  }
  function invoke(f, args, kw) {
    const r = f.impl(...bind(f, args, kw));
    return r === undefined ? null : r;
  }

  function call(f, args, kw) {
    if (kw && kw.length === 0) kw = undefined;
    if (typeof f === 'function' && own(f, '__sig')) return invoke(f, args, kw);
    if (f instanceof BoundMethod) return call(f.fn, [f.self, ...args], kw);
    if (f instanceof PyClass) return instantiate(f, args, kw);
    if (f instanceof ForeignFn) return callForeign(f, args, kw);
    const m = special(f, '__call__');
    if (m) return call(m, [f, ...args], kw);
    if (typeof f === 'function') return callForeign(new ForeignFn(undefined, f, f.name || 'function'), args, kw);
    throw err('TypeError', "'" + typeName(f) + "' object is not callable");
  }

  // crt's calls that take text: a number is typed or looked for as no text of it, so it is refused, as there.
  const TEXTFIRST = new Set(['Send', 'SendKeys', 'SendSpecial', 'WaitForString', 'WaitForStrings', 'ReadString', 'Connect', 'ConnectInTab', 'MessageBox', 'Prompt']);
  function callForeign(f, args, kw) {
    if (kw) throw err('TypeError', f.name + '() takes no keyword arguments');
    if (TEXTFIRST.has(f.name) && args.length) {
      const a = args[0];
      const lists = f.name === 'WaitForStrings' || f.name === 'ReadString';
      const texts = lists && isArr(a) ? a : [a];
      for (const t of texts) if (typeof t !== 'string') throw err('TypeError', f.name + '() argument must be str, not ' + typeName(t));
    }
    // (After crt.Quit() nothing more of the script runs: what it printed and wrote goes out before.)
    if (f.name === 'Quit' && f.of === crt) flush();
    return fromJs(f.fn.apply(f.of, args.map(toJs)));
  }
  function toJs(x) {
    if (x === undefined) return null;
    if (x === null || typeof x === 'string' || typeof x === 'number' || typeof x === 'boolean') return x;
    if (x instanceof PyFloat) return x.v;
    if (isArr(x)) return Array.from(x, toJs);
    if (x instanceof PyDict) {
      const o = {};
      for (const [k, v] of x.map.values()) {
        if (typeof k !== 'string' || k === '__proto__') throw err('TypeError', 'keywords must be strings');
        o[k] = toJs(v);
      }
      return o;
    }
    if (isFn(x) || x instanceof BoundMethod || x instanceof PyObject && special(x, '__call__')) return (...a) => toJs(call(x, a.map(fromJs)));
    if (x instanceof ForeignFn) return x.fn;
    if (!(x instanceof Py) && !(x instanceof PyExc) && typeof x === 'object') return x;
    throw err('TypeError', 'a ' + typeName(x) + ' cannot be given to this call');
  }
  function fromJs(v) {
    if (v === undefined || v === null) return null;
    if (typeof v === 'number') return Number.isSafeInteger(v) ? (v === 0 ? 0 : v) : flt(v);
    if (isArr(v)) return Array.from(v, fromJs);
    if (typeof v === 'function' && !own(v, '__sig')) return new ForeignFn(undefined, v, v.name || 'function');
    return v;
  }

  function instantiate(cls, args, kw) {
    if (cls.make) return invoke(cls.make, args, kw);
    if (cls === T.object) {
      if (args.length || kw) throw err('TypeError', 'object() takes no arguments');
      return new PyObject(cls);
    }
    if (!cls.user && !cls.exc) throw err('TypeError', "cannot create '" + cls.name + "' instances");
    const o = cls.exc ? new PyExc(cls, args) : new PyObject(cls);
    const init = lookup(cls, '__init__');
    if (init) call(init, [o, ...args], kw);
    else if (args.length || kw) throw err('TypeError', cls.name + '() takes no arguments');
    if (cls.exc) say(o);
    return o;
  }
  // What the engine shows of an error nothing caught.
  function say(e) {
    try { e.message = str(e); } catch (_) { e.message = ''; }
    return e;
  }

  // ---- Attributes ----

  const RESTRICTED = new Set(['constructor', '__proto__', 'prototype']);
  function noAttr(x, name) {
    if (/^__\w+__$/.test(name)) return refused(name + ' of a ' + typeName(x) + ' is not supported in ZestSSH Python scripts.');
    const t = x instanceof PyClass ? null : typeOf(x);
    for (let c = x instanceof PyClass ? x : t; c; c = c.base) {
      if (c.lacks && c.lacks.has(name)) return refused("'" + name + "' of " + c.name + ' is not supported in ZestSSH Python scripts.');
    }
    if (x instanceof PyModule) {
      return x.lacks && x.lacks.has(name)
        ? refused(x.name + '.' + name + ' is not supported in ZestSSH Python scripts.')
        : err('AttributeError', "module '" + x.name + "' has no attribute '" + name + "'");
    }
    if (x instanceof PyClass) return err('AttributeError', "type object '" + x.name + "' has no attribute '" + name + "'");
    return err('AttributeError', "'" + (t ? t.name : 'object') + "' object has no attribute '" + name + "'");
  }
  function bound(m, x, cls) {
    if (isFn(m)) return new BoundMethod(m, x);
    if (m instanceof PyStatic) return m.fn;
    if (m instanceof PyClassMethod) return new BoundMethod(m.fn, cls);
    if (m instanceof PyProp) return typeof m.get === 'function' && !own(m.get, '__sig') ? m.get(x) : call(m.get, [x]);
    return m;
  }
  function find(x, name) {
    if (x instanceof PyObject || x instanceof PyExc) {
      const m = lookup(x.cls, name);
      if (m instanceof PyProp) return bound(m, x, x.cls);
      const v = x.d.get(name);
      if (v !== undefined) return v;
      if (m !== undefined) return bound(m, x, x.cls);
      if (name === '__class__') return x.cls;
      if (name === 'args' && x instanceof PyExc) return mkTuple(Array.from(x.args));
      if (name === '__cause__' && x instanceof PyExc) return x.cause_ === undefined ? null : x.cause_;
      return undefined;
    }
    if (x instanceof PyClass) {
      if (name === '__name__' || name === '__qualname__') return x.name;
      if (name === '__base__') return x.base;
      const m = lookup(x, name);
      if (m === undefined || m instanceof PyProp) return m;
      if (m instanceof PyStatic) return m.fn;
      if (m instanceof PyClassMethod) return new BoundMethod(m.fn, x);
      return m;
    }
    if (x instanceof PyModule) return own(x.d, name) ? x.d[name] : undefined;
    if (x instanceof PySuper) {
      const m = lookup(x.cls.base, name);
      if (m !== undefined) return bound(m, x.self, x.self.cls);
      if (name === '__init__') return bf('__init__', '*args, **kwargs', () => null);
      return undefined;
    }
    const t = typeOf(x);
    if (t) {
      if (name === '__class__') return t;
      if (isFn(x)) {
        if (name === '__name__') return x.pyName;
        if (x.d && x.d.has(name)) return x.d.get(name);
      }
      if (x instanceof ForeignFn || x instanceof BoundMethod) {
        if (name === '__name__') return x instanceof BoundMethod ? x.fn.pyName : x.name;
      }
      if (x instanceof PyTuple && x.fields && x.fields[name] !== undefined) return x[x.fields[name]];
      const m = lookup(t, name);
      return m === undefined ? undefined : bound(m, x, t);
    }
    // crt, zest and what they give.
    for (let o = x; o && o !== Object.prototype && o !== Function.prototype; o = Object.getPrototypeOf(o)) {
      if (own(o, name)) {
        const v = x[name];
        return typeof v === 'function' && !own(v, '__sig') ? new ForeignFn(x, v, name) : fromJs(v);
      }
    }
    // (crt says itself what it does not have.)
    if (!(name in Object.prototype)) void x[name];
    return undefined;
  }
  function getattr(x, name) {
    if (RESTRICTED.has(name)) throw err('AttributeError', "access to attribute '" + name + "' is restricted in the ZestSSH sandbox");
    const v = find(x, name);
    if (v === undefined) throw noAttr(x, name);
    return v;
  }
  function setattr(x, name, v) {
    if (RESTRICTED.has(name)) throw err('AttributeError', "access to attribute '" + name + "' is restricted in the ZestSSH sandbox");
    if (x instanceof PyObject || x instanceof PyExc) {
      const m = lookup(x.cls, name);
      if (m instanceof PyProp) {
        if (!m.set) throw err('AttributeError', "property '" + name + "' of '" + x.cls.name + "' object has no setter");
        call(m.set, [x, v]);
        return;
      }
      if (name === 'args' && x instanceof PyExc) { x.args = Array.from(iter(v)); return; }
      if (name.startsWith('__') && name.endsWith('__')) throw refused('Setting ' + name + ' is not supported in ZestSSH Python scripts.');
      x.d.set(name, v);
      return;
    }
    if (x instanceof PyClass && x.user) { x.d.set(name, v); return; }
    if (isFn(x) && x.d) { x.d.set(name, v); return; }
    if (typeOf(x) || x instanceof PyClass) {
      if (find(x, name) !== undefined) throw err('AttributeError', "'" + typeName(x) + "' object attribute '" + name + "' is read-only");
      throw noAttr(x, name);
    }
    if (!(name in x)) {
      void x[name];
      throw noAttr(x, name);
    }
    x[name] = toJs(v);
  }
  function delattr(x, name) {
    if (!((x instanceof PyObject || x instanceof PyClass && x.user) && x.d.has(name))) throw noAttr(x, name);
    x.d.delete(name);
  }
  function callMethod(x, name, args, kw) {
    if (typeof x === 'string' || isArr(x) || x instanceof PyDict || x instanceof PySet) {
      const m = lookup(typeOf(x), name);
      if (isFn(m)) return invoke(m, [x, ...args], kw);
    }
    return call(getattr(x, name), args, kw);
  }

  const REFUSEDSPECIAL = ['__getattr__', '__getattribute__', '__setattr__', '__delattr__', '__new__', '__hash__', '__del__', '__init_subclass__', '__get__', '__set__', '__format__', '__metaclass__', '__index__', '__int__', '__float__', '__reversed__', '__missing__', '__delitem__'];
  function cls(name, base) {
    if (base !== null && !(base instanceof PyClass)) throw err('TypeError', 'a base of class ' + name + ' is not a class');
    if (base && !base.user && !base.exc && base !== T.object) throw refused('A class made from ' + base.name + ' is not supported in ZestSSH Python scripts.');
    const c = new PyClass(name, base || T.object);
    c.user = true;
    return c;
  }
  function clsDone(c) {
    for (const n of REFUSEDSPECIAL) if (c.d.has(n)) throw refused('A class with ' + n + ' is not supported in ZestSSH Python scripts.');
    return c;
  }
  function superOf(c, self) {
    if (!isSub(self instanceof PyClass ? self : typeOf(self), c)) throw err('TypeError', 'super(type, obj): obj must be an instance or subtype of type');
    return new PySuper(c, self);
  }

  // ---- Truth, order, going over ----

  function bool(x) {
    switch (typeof x) {
      case 'boolean': return x;
      case 'string': return x.length > 0;
      case 'number': return x !== 0;
      case 'bigint': return x !== 0n;
      case 'function': return true;
      case 'undefined': return false;
    }
    if (x === null) return false;
    if (isArr(x)) return x.length > 0;
    if (x instanceof PyFloat) return x.v !== 0;
    if (x instanceof PyDict || x instanceof PySet || x instanceof PyView) return x.size > 0;
    if (x instanceof PyRange) return x.length > 0;
    if (x instanceof PyDelta) return x.us !== 0;
    const m = special(x, '__bool__');
    if (m) return bool(call(m, [x]));
    const l = special(x, '__len__');
    return l ? bool(call(l, [x])) : true;
  }
  const SURROGATE = /[\ud800-\udfff]/;
  const points = (s) => (SURROGATE.test(s) ? Array.from(s) : s);
  function len(x) {
    if (typeof x === 'string') return points(x).length;
    if (isArr(x) || x instanceof PyRange) return x.length;
    if (x instanceof PyDict || x instanceof PySet || x instanceof PyView) return x.size;
    const m = special(x, '__len__');
    if (m) return call(m, [x]);
    throw err('TypeError', "object of type '" + typeName(x) + "' has no len()");
  }
  // Something `for` can go over. (A list is gone over as it is now, also where the loop changes it, as there.)
  function iter(x) {
    if (typeof x === 'string' || isArr(x)) return x;
    if (x instanceof PyDict) return new PyView(x, 'keys');
    if (x instanceof PyView || x instanceof PySet || x instanceof PyRange || x instanceof PyIter || x instanceof PyFile) return x;
    const m = special(x, '__iter__');
    if (m) {
      const it = call(m, [x]);
      return it === x ? { [Symbol.iterator]: () => stepping(x) } : iter(it);
    }
    if (special(x, '__next__')) return { [Symbol.iterator]: () => stepping(x) };
    throw err('TypeError', "'" + typeName(x) + "' object is not iterable");
  }
  function stepping(x) {
    const m = special(x, '__next__');
    if (!m) throw err('TypeError', "'" + typeName(x) + "' object is not an iterator");
    return {
      next() {
        try {
          return { done: false, value: call(m, [x]) };
        } catch (e) {
          if (e instanceof PyExc && isSub(e.cls, X.StopIteration)) return { done: true, value: undefined };
          throw e;
        }
      }
    };
  }
  const listOf = (x) => Array.from(iter(x));

  function eq(a, b) {
    if (a === b) return true;
    const na = isNum(a), nb = isNum(b);
    if (na && nb) return raw(a) == raw(b);
    if (na || nb || typeof a === 'string' && typeof b === 'string' || a === null || b === null) {
      if (!(a instanceof PyObject || b instanceof PyObject)) return false;
    }
    if (isArr(a) && isArr(b)) {
      if (a instanceof PyTuple !== b instanceof PyTuple || a.length !== b.length) return false;
      for (let i = 0; i < a.length; i++) if (!eq(a[i], b[i])) return false;
      return true;
    }
    if (a instanceof PyDict && b instanceof PyDict) {
      if (a.size !== b.size) return false;
      for (const [k, e] of a.map) { const f = b.map.get(k); if (!f || !eq(e[1], f[1])) return false; }
      return true;
    }
    const sa = setLike(a), sb = setLike(b);
    if (sa && sb) return sa.size === sb.size && subset(sa, sb);
    if (a instanceof PyRange && b instanceof PyRange) return a.length === b.length && (a.length === 0 || a.start === b.start && (a.length === 1 || a.step === b.step));
    if (a instanceof PyDate && b instanceof PyDate) return a.t === b.t && a.us === b.us;
    if (a instanceof PyDelta && b instanceof PyDelta) return a.us === b.us;
    if (a instanceof BoundMethod && b instanceof BoundMethod) return a.fn === b.fn && a.self === b.self;
    const m = special(a, '__eq__');
    if (m) return bool(call(m, [a, b]));
    const n = special(b, '__eq__');
    return n ? bool(call(n, [b, a])) : false;
  }
  function ne(a, b) {
    const m = special(a, '__ne__');
    return m ? bool(call(m, [a, b])) : !eq(a, b);
  }
  const setLike = (x) => (x instanceof PySet ? x : x instanceof PyView && x.kind !== 'values' ? new PySet(x) : null);
  const subset = (a, b) => { for (const k of a.map.keys()) if (!b.map.has(k)) return false; return true; };

  const ORDER = { '<': [(a, b) => a < b, '__lt__', '__gt__'], '<=': [(a, b) => a <= b, '__le__', '__ge__'], '>': [(a, b) => a > b, '__gt__', '__lt__'], '>=': [(a, b) => a >= b, '__ge__', '__le__'] };
  function order(op, a, b) {
    const [test, mine, other] = ORDER[op];
    if (isNum(a) && isNum(b)) return test(raw(a), raw(b));
    if (typeof a === 'string' && typeof b === 'string') {
      if (!SURROGATE.test(a) && !SURROGATE.test(b)) return test(a, b);
      const x = Array.from(a), y = Array.from(b);
      for (let i = 0; i < x.length && i < y.length; i++) if (x[i] !== y[i]) return test(x[i].codePointAt(0), y[i].codePointAt(0));
      return test(x.length, y.length);
    }
    if (isArr(a) && isArr(b) && a instanceof PyTuple === b instanceof PyTuple) {
      for (let i = 0; i < a.length && i < b.length; i++) if (!eq(a[i], b[i])) return order(op, a[i], b[i]);
      return test(a.length, b.length);
    }
    const sa = setLike(a), sb = setLike(b);
    if (sa && sb) {
      const [x, y] = op[0] === '<' ? [sa, sb] : [sb, sa];
      return subset(x, y) && (op.length === 2 || x.size < y.size);
    }
    if (a instanceof PyDate && b instanceof PyDate && a.t === b.t || a instanceof PyDelta && b instanceof PyDelta) return test(a.us, b.us);
    const m = special(a, mine);
    if (m) return bool(call(m, [a, b]));
    const n = special(b, other);
    if (n) return bool(call(n, [b, a]));
    throw err('TypeError', "'" + op + "' not supported between instances of '" + typeName(a) + "' and '" + typeName(b) + "'");
  }
  const lt = (a, b) => order('<', a, b);

  function isIn(x, box) {
    if (typeof box === 'string') {
      if (typeof x !== 'string') throw err('TypeError', "'in <string>' requires string as left operand, not " + typeName(x));
      return box.includes(x);
    }
    if (box instanceof PyDict || box instanceof PySet) return box.has(x);
    if (box instanceof PyView && box.kind === 'keys') return box.of.has(x);
    if (box instanceof PyRange && isInt(x)) {
      const i = (Number(raw(x)) - box.start) / box.step;
      return Number.isInteger(i) && i >= 0 && i < box.length;
    }
    const m = special(box, '__contains__');
    if (m) return bool(call(m, [box, x]));
    if (typeOf(box) && !special(box, '__iter__') && box instanceof PyObject || isNum(box) || box === null) throw err('TypeError', "argument of type '" + typeName(box) + "' is not iterable");
    for (const y of iter(box)) if (y === x || eq(y, x)) return true;
    return false;
  }

  // ---- Text of values ----

  function floatText(n) {
    if (Number.isNaN(n)) return 'nan';
    if (!Number.isFinite(n)) return n > 0 ? 'inf' : '-inf';
    if (Object.is(n, -0)) return '-0.0';
    const abs = Math.abs(n);
    if (abs >= 1e16 || abs > 0 && abs < 1e-4) return n.toExponential().replace(/e([+-])(\d)$/, 'e$10$2');
    const t = String(n);
    return t.includes('.') ? t : t + '.0';
  }
  const PLAIN = /^[\x20-\x26\x28-\x5b\x5d-\x7e]*$/;
  function reprText(s) {
    if (PLAIN.test(s)) return "'" + s + "'";
    const q = s.includes("'") && !s.includes('"') ? '"' : "'";
    let out = q;
    for (const c of s) {
      const u = c.codePointAt(0);
      if (c === q || c === '\\') out += '\\' + c;
      else if (c === '\n') out += '\\n';
      else if (c === '\r') out += '\\r';
      else if (c === '\t') out += '\\t';
      else if (u < 32 || u === 127) out += '\\x' + u.toString(16).padStart(2, '0');
      else if (u > 127 && /[\p{C}\p{Z}]/u.test(c)) out += u < 256 ? '\\x' + u.toString(16) : u < 65536 ? '\\u' + u.toString(16).padStart(4, '0') : '\\U' + u.toString(16).padStart(8, '0');
      else out += c;
    }
    return out + q;
  }
  const showing = new Set();
  function within(x, again, show) {
    if (showing.has(x)) return again;
    showing.add(x);
    try { return show(); } finally { showing.delete(x); }
  }
  const joined = (items) => Array.from(items, repr).join(', ');
  function repr(x) {
    switch (typeof x) {
      case 'string': return reprText(x);
      case 'number': case 'bigint': return String(x);
      case 'boolean': return x ? 'True' : 'False';
      case 'function': return '<function ' + (x.pyName || x.name) + '>';
      case 'undefined': return 'None';
    }
    if (x === null) return 'None';
    if (x instanceof PyFloat) return floatText(x.v);
    if (x instanceof PyTuple && x.shown) return x.shown + '(' + Object.keys(x.fields).map((n, i) => n + '=' + repr(x[i])).join(', ') + ')';
    if (x instanceof PyTuple) return within(x, '(...)', () => '(' + joined(x) + (x.length === 1 ? ',)' : ')'));
    if (isArr(x)) return within(x, '[...]', () => '[' + joined(x) + ']');
    if (x instanceof PyDict) return within(x, '{...}', () => '{' + Array.from(x.map.values(), (e) => repr(e[0]) + ': ' + repr(e[1])).join(', ') + '}');
    if (x instanceof PySet) return x.size ? '{' + joined(x) + '}' : 'set()';
    if (x instanceof PyView) return x.t.name + '([' + joined(x) + '])';
    if (x instanceof PyRange) return 'range(' + x.start + ', ' + x.stop + (x.step === 1 ? ')' : ', ' + x.step + ')');
    if (x instanceof PyClass) return "<class '" + (x.user ? '__main__.' : '') + (x.module ? x.module + '.' : '') + x.name + "'>";
    const m = special(x, '__repr__');
    if (m) return text(call(m, [x]), '__repr__');
    if (x instanceof PyExc) return x.cls.name + '(' + joined(x.args) + ')';
    if (x instanceof PyDate || x instanceof PyDelta || x instanceof PyMatch || x instanceof PyPattern) return x.repr();
    if (x instanceof PyObject) return '<__main__.' + x.cls.name + ' object>';
    if (x instanceof PyModule) return "<module '" + x.name + "'>";
    if (x instanceof BoundMethod) return '<bound method ' + x.fn.pyName + '>';
    return '<' + typeName(x) + ' object>';
  }
  function text(x, where) {
    if (typeof x !== 'string') throw err('TypeError', where + ' returned non-string (type ' + typeName(x) + ')');
    return x;
  }
  function str(x) {
    if (typeof x === 'string') return x;
    if (x instanceof PyDate || x instanceof PyDelta) return x.text();
    const m = special(x, '__str__');
    return m ? text(call(m, [x]), '__str__') : repr(x);
  }
  function needText(x, where) {
    if (typeof x !== 'string') throw err('TypeError', where + ' must be str, not ' + typeName(x));
    return x;
  }
  function index(x, what) {
    if (typeof x === 'number') return x;
    if (typeof x === 'boolean') return x ? 1 : 0;
    if (typeof x === 'bigint') return Number(x);
    throw err('TypeError', (what || "'" + typeName(x) + "' object cannot be interpreted as an integer"));
  }

  // ---- Arithmetic ----

  const DUNDER = { add: ['+', '__add__', '__radd__'], sub: ['-', '__sub__', '__rsub__'], mul: ['*', '__mul__', '__rmul__'], truediv: ['/', '__truediv__', '__rtruediv__'], floordiv: ['//', '__floordiv__', '__rfloordiv__'], mod: ['%', '__mod__', '__rmod__'], pow: ['** or pow()', '__pow__', '__rpow__'], bitOr: ['|', '__or__', '__ror__'], bitAnd: ['&', '__and__', '__rand__'], bitXor: ['^', '__xor__', '__rxor__'], lshift: ['<<', '__lshift__', '__rlshift__'], rshift: ['>>', '__rshift__', '__rrshift__'] };
  function other(fn, a, b) {
    const [sign, mine, theirs] = DUNDER[fn];
    const m = special(a, mine);
    if (m) return call(m, [a, b]);
    const n = special(b, theirs);
    if (n) return call(n, [b, a]);
    throw err('TypeError', 'unsupported operand type(s) for ' + sign + ": '" + typeName(a) + "' and '" + typeName(b) + "'");
  }
  // (A whole result is one JavaScript has exactly; any other is worked out as a bigint.)
  function whole(n, exact) { return n >= -MAXSAFE && n <= MAXSAFE ? (n === 0 ? 0 : n) : small(exact()); }

  function add(a, b) {
    if (typeof a === 'number' && typeof b === 'number') return whole(a + b, () => BigInt(a) + BigInt(b));
    if (typeof a === 'string') {
      if (typeof b === 'string') return a + b;
      if (!special(b, '__radd__')) throw err('TypeError', 'can only concatenate str (not "' + typeName(b) + '") to str');
    }
    if (isInt(a) && isInt(b)) return small(big(a) + big(b));
    if (isNum(a) && isNum(b)) return flt(dbl(a) + dbl(b));
    if (isArr(a) && isArr(b) && a instanceof PyTuple === b instanceof PyTuple) {
      const out = Array.from(a);
      for (const x of b) out.push(x);
      return a instanceof PyTuple ? mkTuple(out) : out;
    }
    if (isArr(a) && !special(b, '__radd__')) throw err('TypeError', 'can only concatenate ' + typeName(a) + ' (not "' + typeName(b) + '") to ' + typeName(a));
    if (a instanceof PyDelta && b instanceof PyDelta) return new PyDelta(a.us + b.us);
    if (a instanceof PyDate && b instanceof PyDelta) return a.moved(b.us);
    if (a instanceof PyDelta && b instanceof PyDate) return b.moved(a.us);
    return other('add', a, b);
  }
  function sub(a, b) {
    if (typeof a === 'number' && typeof b === 'number') return whole(a - b, () => BigInt(a) - BigInt(b));
    if (isInt(a) && isInt(b)) return small(big(a) - big(b));
    if (isNum(a) && isNum(b)) return flt(dbl(a) - dbl(b));
    const sa = setLike(a), sb = setLike(b);
    if (sa && sb) return new PySet(Array.from(sa).filter((x) => !sb.has(x)));
    if (a instanceof PyDelta && b instanceof PyDelta) return new PyDelta(a.us - b.us);
    if (a instanceof PyDate && b instanceof PyDelta) return a.moved(b.us, -1);
    if (a instanceof PyDate && b instanceof PyDate && a.t === b.t) return new PyDelta(a.us - b.us);
    return other('sub', a, b);
  }
  function times(items, n) {
    const out = [];
    for (let i = 0; i < n; i++) for (const x of items) out.push(x);
    return items instanceof PyTuple ? mkTuple(out) : out;
  }
  function mul(a, b) {
    if (typeof a === 'number' && typeof b === 'number') return whole(a * b, () => BigInt(a) * BigInt(b));
    if (isInt(a) && isInt(b)) return small(big(a) * big(b));
    if (isNum(a) && isNum(b)) return flt(dbl(a) * dbl(b));
    if (isInt(a) && (typeof b === 'string' || isArr(b))) return mul(b, a);
    if (isInt(b)) {
      if (typeof a === 'string') return a.repeat(Math.max(0, index(b)));
      if (isArr(a)) return times(a, index(b));
    }
    if (typeof a === 'string' || isArr(a)) if (!special(b, '__rmul__')) throw err('TypeError', "can't multiply sequence by non-int of type '" + typeName(b) + "'");
    if (a instanceof PyDelta && isInt(b)) return new PyDelta(a.us * index(b));
    if (b instanceof PyDelta && isInt(a)) return new PyDelta(b.us * index(a));
    if (a instanceof PyDelta && b instanceof PyFloat) { const [n, d] = ratio(b.v); return new PyDelta(bankers(BigInt(a.us) * n, d)); }
    if (b instanceof PyDelta && a instanceof PyFloat) return mul(b, a);
    return other('mul', a, b);
  }
  // Two whole numbers past what a float holds, divided once and rounded once.
  function bigRatio(a, b) {
    const neg = a < 0n !== b < 0n;
    if (a < 0n) a = -a;
    if (b < 0n) b = -b;
    const shift = Math.max(0, 70 - (a.toString(2).length - b.toString(2).length));
    const n = a << BigInt(shift);
    let q = n / b;
    if (n % b !== 0n) q |= 1n;
    let v = Number(q);
    for (let s = shift; s > 0; s -= 1000) v *= Math.pow(2, -Math.min(s, 1000));
    if (!Number.isFinite(v)) throw err('OverflowError', 'integer division result too large for a float');
    return neg ? -v : v;
  }
  function truediv(a, b) {
    if (isNum(a) && isNum(b)) {
      if (raw(b) == 0) throw err('ZeroDivisionError', isInt(a) && isInt(b) ? 'division by zero' : 'float division by zero');
      if (typeof raw(a) === 'bigint' || typeof raw(b) === 'bigint') if (isInt(a) && isInt(b)) return flt(bigRatio(big(a), big(b)));
      return flt(dbl(a) / dbl(b));
    }
    if (a instanceof PyDelta && b instanceof PyDelta) return truediv(a.us, b.us);
    if (a instanceof PyDelta && isInt(b)) return new PyDelta(bankers(BigInt(a.us), divisor(b)));
    if (a instanceof PyDelta && b instanceof PyFloat) { const [n, d] = ratio(b.v); return new PyDelta(bankers(BigInt(a.us) * d, divisor(n))); }
    return other('truediv', a, b);
  }
  const divisor = (b) => { if (raw(b) == 0) throw err('ZeroDivisionError', 'integer division or modulo by zero'); return big(b); };
  // The two whole numbers a float is the one by the other of, exactly.
  function ratio(v) {
    if (Number.isNaN(v)) throw err('ValueError', 'cannot convert NaN to integer ratio');
    if (!Number.isFinite(v)) throw err('OverflowError', 'cannot convert Infinity to integer ratio');
    let d = 1n;
    while (!Number.isInteger(v)) { v *= 2; d *= 2n; }
    return [BigInt(v), d];
  }
  function bankers(a, b) {
    if (b < 0n) { a = -a; b = -b; }
    let q = a / b;
    let r = a % b;
    if (r < 0n) { q -= 1n; r += b; }
    if (r * 2n > b || r * 2n === b && q % 2n !== 0n) q += 1n;
    return Number(q);
  }
  function floatDivmod(a, b) {
    if (b === 0) throw err('ZeroDivisionError', 'float floor division by zero');
    let m = a % b;
    let d = (a - m) / b;
    if (m !== 0) {
      if (b < 0 !== m < 0) { m += b; d -= 1; }
    } else m = b < 0 ? -0 : 0;
    let f;
    if (d !== 0) {
      f = Math.floor(d);
      if (d - f > 0.5) f += 1;
    } else f = a / b < 0 ? -0 : 0;
    return [f, m];
  }
  function intDivmod(a, b) {
    if (b == 0) throw err('ZeroDivisionError', 'integer division or modulo by zero');
    if (typeof a === 'number' && typeof b === 'number') {
      let r = a % b;
      if (r !== 0 && r < 0 !== b < 0) r += b;
      const q = Math.round((a - r) / b);
      if (Number.isSafeInteger(a - r)) return [q === 0 ? 0 : q, r === 0 ? 0 : r];
    }
    const x = big(a), y = big(b);
    let q = x / y;
    let r = x % y;
    if (r !== 0n && r < 0n !== y < 0n) { r += y; q -= 1n; }
    return [small(q), small(r)];
  }
  function divmod_(fn, a, b) {
    if (isInt(a) && isInt(b)) return intDivmod(raw(a), raw(b));
    if (isNum(a) && isNum(b)) return floatDivmod(dbl(a), dbl(b)).map(flt);
    if (a instanceof PyDelta && b instanceof PyDelta) { const [q, r] = intDivmod(a.us, b.us); return [q, new PyDelta(r)]; }
    if (a instanceof PyDelta && isInt(b) && fn === 'floordiv') return [new PyDelta(intDivmod(a.us, raw(b))[0])];
    return null;
  }
  function floordiv(a, b) { const r = divmod_('floordiv', a, b); return r ? r[0] : other('floordiv', a, b); }
  function mod(a, b) {
    if (typeof a === 'string') return percent(a, b);
    if (isInt(a) && isInt(b) && raw(b) == 0) throw err('ZeroDivisionError', 'integer modulo by zero');
    if (isNum(a) && isNum(b) && raw(b) == 0) throw err('ZeroDivisionError', 'float modulo');
    const r = divmod_('mod', a, b);
    return r ? r[1] : other('mod', a, b);
  }
  function pow(a, b) {
    if (isInt(a) && isInt(b) && raw(b) >= 0) {
      const n = Math.pow(Number(raw(a)), Number(raw(b)));
      return whole(n, () => big(a) ** big(b));
    }
    if (isNum(a) && isNum(b)) {
      const x = dbl(a), y = dbl(b);
      if (x === 0 && y < 0) throw err('ZeroDivisionError', '0.0 cannot be raised to a negative power');
      if (x < 0 && Number.isFinite(x) && Number.isFinite(y) && !Number.isInteger(y)) throw refused('A negative number to a power that is not whole is a complex number, which is not supported.');
      // (1 to any power is 1, also to what is not a number.)
      const v = x === 1 || y === 0 || x === -1 && !Number.isFinite(y) && !Number.isNaN(y) ? 1 : Math.pow(x, y);
      if (!Number.isFinite(v) && Number.isFinite(x) && Number.isFinite(y)) throw err('OverflowError', "(34, 'Numerical result out of range')");
      return flt(v);
    }
    return other('pow', a, b);
  }
  function neg(x) {
    if (isInt(x)) return typeof x === 'bigint' ? small(-x) : raw(x) === 0 ? 0 : -raw(x);
    if (x instanceof PyFloat) return flt(-x.v);
    if (x instanceof PyDelta) return new PyDelta(-x.us);
    const m = special(x, '__neg__');
    if (m) return call(m, [x]);
    throw err('TypeError', "bad operand type for unary -: '" + typeName(x) + "'");
  }
  function pos(x) {
    if (isInt(x)) return raw(x);
    if (x instanceof PyFloat || x instanceof PyDelta) return x;
    throw err('TypeError', "bad operand type for unary +: '" + typeName(x) + "'");
  }
  function invert(x) {
    if (isInt(x)) return small(-big(x) - 1n);
    throw err('TypeError', "bad operand type for unary ~: '" + typeName(x) + "'");
  }
  function bits(fn, a, b, ints, sets) {
    if (typeof a === 'boolean' && typeof b === 'boolean' && sets) return ints(big(a), big(b)) !== 0n;
    if (isInt(a) && isInt(b)) return small(ints(big(a), big(b)));
    const sa = setLike(a), sb = setLike(b);
    if (sets && sa && sb) return new PySet(sets(Array.from(sa), Array.from(sb), sa, sb));
    return other(fn, a, b);
  }
  function bitOr(a, b) {
    if (a instanceof PyDict && b instanceof PyDict) return new PyDict([...a.map.values(), ...b.map.values()]);
    return bits('bitOr', a, b, (x, y) => x | y, (x, y) => [...x, ...y]);
  }
  const bitAnd = (a, b) => bits('bitAnd', a, b, (x, y) => x & y, (x, y, sa, sb) => x.filter((v) => sb.has(v)));
  const bitXor = (a, b) => bits('bitXor', a, b, (x, y) => x ^ y, (x, y, sa, sb) => [...x.filter((v) => !sb.has(v)), ...y.filter((v) => !sa.has(v))]);
  function shifted(fn, a, b, go) {
    if (isInt(b) && raw(b) < 0) throw err('ValueError', 'negative shift count');
    return bits(fn, a, b, go, null);
  }
  const lshift = (a, b) => shifted('lshift', a, b, (x, y) => x << y);
  const rshift = (a, b) => shifted('rshift', a, b, (x, y) => x >> y);

  // `a += b`: what can change in place does, so that every name of it sees the change.
  function aug(fn, a, b) {
    if (isList(a)) {
      if (fn === 'add') { for (const x of listOf(b)) a.push(x); return a; }
      if (fn === 'mul') { const out = mul(a, b); a.length = 0; for (const x of out) a.push(x); return a; }
    }
    if (a instanceof PySet && setLike(b) && ['bitOr', 'bitAnd', 'bitXor', 'sub'].includes(fn)) { a.map = OPS[fn](a, b).map; return a; }
    if (a instanceof PyDict && fn === 'bitOr') { update(a, b); return a; }
    const m = special(a, DUNDER[fn][1].replace('__', '__i'));
    return m ? call(m, [a, b]) : OPS[fn](a, b);
  }
  const OPS = { add, sub, mul, truediv, floordiv, mod, pow, bitOr, bitAnd, bitXor, lshift, rshift };

  // ---- Items and slices ----

  function at(i, n, what) {
    const k = i < 0 ? i + n : i;
    if (k < 0 || k >= n) throw err('IndexError', what + ' index out of range');
    return k;
  }
  const needIndex = (i, what) => index(i, what + ' indices must be integers or slices, not ' + typeName(i));
  function getitem(x, i) {
    if (x instanceof PyDict) {
      const v = x.find(i);
      if (v === undefined) throw missing(i);
      return v;
    }
    if (typeof x === 'string') {
      const p = points(x);
      return p[at(index(i, "string indices must be integers, not '" + typeName(i) + "'"), p.length, 'string')];
    }
    if (isArr(x)) return x[at(needIndex(i, typeName(x)), x.length, typeName(x))];
    if (x instanceof PyRange) return x.start + x.step * at(needIndex(i, 'range'), x.length, 'range object');
    if (x instanceof PyMatch) return x.group(i);
    const m = special(x, '__getitem__');
    if (m) return call(m, [x, i]);
    if (!typeOf(x) && typeof i === 'string') {
      const v = find(x, i);
      if (v === undefined) throw missing(i);
      return v;
    }
    throw err('TypeError', "'" + typeName(x) + "' object is not subscriptable");
  }
  function missing(k) {
    const e = new PyExc(X.KeyError, [k]);
    return say(e);
  }
  function setitem(x, i, v) {
    if (x instanceof PyDict) { x.set(i, v); return; }
    if (isList(x)) { x[at(needIndex(i, 'list'), x.length, 'list assignment')] = v; return; }
    const m = special(x, '__setitem__');
    if (m) { call(m, [x, i, v]); return; }
    throw err('TypeError', "'" + typeName(x) + "' object does not support item assignment");
  }
  function delitem(x, i) {
    if (x instanceof PyDict) { if (x.take(i) === undefined) throw missing(i); return; }
    if (isList(x)) { x.splice(at(needIndex(i, 'list'), x.length, 'list assignment'), 1); return; }
    throw err('TypeError', "'" + typeName(x) + "' object doesn't support item deletion");
  }
  // [start, stop, step], as Python works a slice out for something [n] long.
  function bounds(start, stop, step, n) {
    const num = (v) => index(v, 'slice indices must be integers or None or have an __index__ method');
    const st = step === null ? 1 : num(step);
    if (st === 0) throw err('ValueError', 'slice step cannot be zero');
    const low = st > 0 ? 0 : -1;
    const high = st > 0 ? n : n - 1;
    const clamp = (v) => { let k = num(v); if (k < 0) k += n; return Math.min(high, Math.max(low, k)); };
    return [start === null ? (st > 0 ? low : high) : clamp(start), stop === null ? (st > 0 ? high : low) : clamp(stop), st];
  }
  function slice(x, start, stop, step) {
    if (typeof x !== 'string' && !isArr(x) && !(x instanceof PyRange)) {
      if (x instanceof PyObject && special(x, '__getitem__')) throw refused('A slice of an object of your own class is not supported in ZestSSH Python scripts.');
      throw err('TypeError', x instanceof PyDict ? 'unhashable type: \'slice\'' : "'" + typeName(x) + "' object is not subscriptable");
    }
    const seq = typeof x === 'string' ? points(x) : x;
    const [a, b, st] = bounds(start, stop, step, seq.length);
    if (x instanceof PyRange) return new PyRange(x.start + a * x.step, x.start + b * x.step, x.step * st);
    if (st === 1 && typeof seq === 'string') return a < b ? seq.slice(a, b) : '';
    const out = [];
    for (let i = a; st > 0 ? i < b : i > b; i += st) out.push(seq[i]);
    return typeof x === 'string' ? out.join('') : x instanceof PyTuple ? mkTuple(out) : out;
  }
  function setslice(x, start, stop, step, v) {
    if (!isList(x)) throw err('TypeError', "'" + typeName(x) + "' object does not support item assignment");
    const [a, b, st] = bounds(start, stop, step, x.length);
    const items = listOf(v);
    if (st === 1) {
      const tail = x.slice(Math.max(a, b));
      x.length = a;
      for (const y of items) x.push(y);
      for (const y of tail) x.push(y);
      return;
    }
    const at = [];
    for (let i = a; st > 0 ? i < b : i > b; i += st) at.push(i);
    if (at.length !== items.length) throw err('ValueError', 'attempt to assign sequence of size ' + items.length + ' to extended slice of size ' + at.length);
    at.forEach((i, k) => { x[i] = items[k]; });
  }
  function delslice(x, start, stop, step) {
    if (!isList(x)) throw err('TypeError', "'" + typeName(x) + "' object doesn't support item deletion");
    const [a, b, st] = bounds(start, stop, step, x.length);
    const gone = new Set();
    for (let i = a; st > 0 ? i < b : i > b; i += st) gone.add(i);
    const left = x.filter((_, i) => !gone.has(i));
    x.length = 0;
    for (const y of left) x.push(y);
  }
  // The values for `a, b = x`; with [star] (its place, or -1), `a, *b = x`.
  function unpack(x, n, star) {
    if (!isArr(x) && typeof x !== 'string' && !(typeOf(x) && (x instanceof Py))) throw err('TypeError', 'cannot unpack non-iterable ' + typeName(x) + ' object');
    let items;
    if (isArr(x)) items = Array.from(x);
    else {
      // (No more than is asked for is taken of what goes on.)
      items = [];
      for (const v of iter(x)) { items.push(v); if (star < 0 && items.length > n) break; }
    }
    if (star < 0) {
      if (items.length > n) throw err('ValueError', 'too many values to unpack (expected ' + n + ')');
      if (items.length < n) throw err('ValueError', 'not enough values to unpack (expected ' + n + ', got ' + items.length + ')');
      return items;
    }
    if (items.length < n - 1) throw err('ValueError', 'not enough values to unpack (expected at least ' + (n - 1) + ', got ' + items.length + ')');
    const after = n - 1 - star;
    const mid = items.slice(star, items.length - after);
    return [...items.slice(0, star), mid, ...items.slice(items.length - after)];
  }

  // ---- Exceptions ----

  const tooDeep = (e) => typeof e === 'object' && e !== null && (e.name === 'InternalError' || e.name === 'RangeError') && /stack/i.test(e.message);
  // [e] as Python code sees it: what crt or ZestSSH refused is a ScriptError.
  const seen = new WeakMap();
  function caught(e) {
    if (e instanceof PyExc) return e;
    if (typeof e !== 'object' || e === null) return err('RuntimeError', String(e));
    if (seen.has(e)) return seen.get(e);
    let x;
    if (tooDeep(e)) x = err('RecursionError', 'maximum recursion depth exceeded');
    else {
      x = err('ScriptError', String(e.message));
      if (typeof e.code === 'string') x.d.set('code', e.code);
    }
    x.from = e;
    seen.set(e, x);
    return x;
  }
  function catches(e, types) {
    if (typeof globalThis.__CrtQuitSignal === 'function' && e instanceof globalThis.__CrtQuitSignal) return false;
    if (types === null) return true;
    const x = caught(e);
    for (const t of types instanceof PyTuple ? types : [types]) {
      if (!(t instanceof PyClass) || !t.exc) throw err('TypeError', 'catching classes that do not inherit from BaseException is not allowed');
      if (isSub(x.cls, t)) return true;
    }
    return false;
  }
  function raised(x, cause) {
    let e = x instanceof PyClass && x.exc ? instantiate(x, []) : x;
    if (!(e instanceof PyExc)) throw err('TypeError', 'exceptions must derive from BaseException');
    if (cause !== undefined) e.cause_ = cause;
    if (e.from) return e.from;
    return say(e);
  }
  function asserted(message) {
    return raised(message === undefined ? err('AssertionError') : instantiate(X.AssertionError, [message]));
  }
  // How the script ended: sys.exit() with nothing, None or 0 is a good end.
  function ended(e) {
    if (e instanceof PyExc && isSub(e.cls, X.SystemExit)) {
      const code = e.args.length ? e.args[0] : null;
      if (code === null || code === 0 || code === false) {
        flush();
        crt.Quit();
      }
    }
    return tooDeep(e) ? err('RecursionError', 'maximum recursion depth exceeded') : e;
  }
  function enter(cm) {
    if (cm instanceof PyFile) { cm.check(); return cm; }
    const m = special(cm, '__enter__');
    if (!m || !special(cm, '__exit__')) throw err('TypeError', "'" + typeName(cm) + "' object does not support the context manager protocol");
    const v = call(m, [cm]);
    return v;
  }
  function exit(cm) {
    if (cm instanceof PyFile) { cm.close(); return; }
    call(special(cm, '__exit__'), [cm, null, null, null]);
  }
  function exitWith(cm, e) {
    if (typeof globalThis.__CrtQuitSignal === 'function' && e instanceof globalThis.__CrtQuitSignal) return false;
    if (cm instanceof PyFile) { cm.close(); return false; }
    const x = caught(e);
    return bool(call(special(cm, '__exit__'), [cm, x.cls, x, null]));
  }

  // ---- Numbers as text, to any digit, rounded as Python rounds (half to even, on the exact value) ----

  const bitsOf = new DataView(new ArrayBuffer(8));
  // [x] (more than 0) times 10 to the [p], as a whole number.
  function scaled(x, p) {
    if (x === 0) return 0n;
    bitsOf.setFloat64(0, x);
    const b = bitsOf.getBigUint64(0);
    let e = Number((b >> 52n) & 0x7ffn);
    let m = b & 0xfffffffffffffn;
    if (e === 0) e = 1; else m |= 0x10000000000000n;
    e -= 1075;
    let num = m, den = 1n;
    if (e >= 0) num <<= BigInt(e); else den <<= BigInt(-e);
    if (p >= 0) num *= 10n ** BigInt(p); else den *= 10n ** BigInt(-p);
    let q = num / den;
    const r = (num % den) * 2n;
    if (r > den || r === den && q % 2n === 1n) q += 1n;
    return q;
  }
  function fixedText(x, p) {
    if (p > 5000) throw refused('More than 5000 digits after the point are not supported.');
    const s = scaled(x, p).toString().padStart(p + 1, '0');
    return p === 0 ? s : s.slice(0, -p) + '.' + s.slice(-p);
  }
  // The first [n] digits of [x], and the power of ten of the first.
  function digitsOf(x, n) {
    if (n > 5000) throw refused('More than 5000 digits are not supported.');
    if (x === 0) return ['0'.repeat(n), 0];
    let e = Number(x.toExponential().split('e')[1]);
    for (;;) {
      const s = scaled(x, n - 1 - e).toString();
      if (s.length < n || s === '0') e--;
      else if (s.length > n) e++;
      else return [s, e];
    }
  }
  const expText = (e) => 'e' + (e < 0 ? '-' : '+') + String(Math.abs(e)).padStart(2, '0');
  function expForm(x, p) {
    const [d, e] = digitsOf(x, p + 1);
    return d[0] + (p ? '.' + d.slice(1) : '') + expText(e);
  }
  const noZeros = (s) => (s.includes('.') ? s.replace(/0+$/, '').replace(/\.$/, '') : s);
  function general(x, p, dot0) {
    const n = p || 1;
    const [d, e] = digitsOf(x, n);
    if (e < -4 || e >= (dot0 ? n - 1 : n)) return noZeros(d[0] + '.' + d.slice(1)) + expText(e);
    const s = noZeros(e >= 0 ? d.slice(0, e + 1) + '.' + d.slice(e + 1) : '0.' + '0'.repeat(-e - 1) + d);
    return dot0 && !s.includes('.') ? s + '.0' : s;
  }
  // [x] (0 or more, or not a number) in the form [type] says.
  function floatForm(x, type, p) {
    if (!Number.isFinite(x)) return Number.isNaN(x) ? 'nan' : 'inf';
    switch (type) {
      case 'f': return fixedText(x, p === undefined ? 6 : p);
      case 'e': return expForm(x, p === undefined ? 6 : p);
      case 'g': return general(x, p === undefined ? 6 : p, false);
    }
    return p === undefined ? floatText(x) : general(x, p, true);
  }
  const isNeg = (v) => v < 0 || Object.is(v, -0);
  function pad(body, width, fill, align) {
    const n = width - len(body);
    if (n <= 0) return body;
    if (align === '<') return body + fill.repeat(n);
    if (align === '^') return fill.repeat(n >> 1) + body + fill.repeat(n - (n >> 1));
    return fill.repeat(n) + body;
  }
  const SPEC = /^(?:([\s\S])([<>=^])|([<>=^]))?([-+ ])?(z)?(#)?(0)?(\d+)?([,_])?(?:\.(\d+))?([a-zA-Z%])?$/u;
  function group(digits, by, sign) {
    let out = '';
    for (let i = digits.length; i > 0; i -= by) out = digits.slice(Math.max(0, i - by), i) + (out ? sign + out : '');
    return out;
  }
  function format(x, spec) {
    if (spec === '') return str(x);
    if (x instanceof PyDate) return x.strftime(spec);
    const kind = typeof x === 'string' ? 'str' : isInt(x) ? 'int' : x instanceof PyFloat ? 'float' : null;
    if (!kind) {
      if (x instanceof PyObject && lookup(x.cls, '__format__')) throw refused('__format__ is not supported in ZestSSH Python scripts.');
      throw err('TypeError', 'unsupported format string passed to ' + typeName(x) + '.__format__');
    }
    const m = SPEC.exec(spec);
    if (!m) throw err('ValueError', "Invalid format specifier '" + spec + "' for object of type '" + typeName(x) + "'");
    let fill = m[1];
    let align = m[2] || m[3];
    const sign = m[4], alt = m[6], width = m[8] ? Number(m[8]) : 0, by = m[9];
    const prec = m[10] === undefined ? undefined : Number(m[10]);
    let type = m[11] || '';
    if (m[7]) {
      if (fill === undefined) fill = '0';
      if (!align) align = kind === 'str' ? '<' : '=';
    }
    if (fill === undefined) fill = ' ';
    if (m[5]) throw refused("The 'z' of a format is not supported.");
    const unknown = () => err('ValueError', "Unknown format code '" + type + "' for object of type '" + typeName(x) + "'");
    if (type === 'n') throw refused("The format code 'n' (the computer's own language) is not supported.");
    if (kind === 'str') {
      if (type && type !== 's') throw unknown();
      if (sign) throw err('ValueError', sign === ' ' ? 'Space not allowed in string format specifier' : 'Sign not allowed in string format specifier');
      if (alt) throw err('ValueError', 'Alternate form (#) not allowed in string format specifier');
      if (by) throw err('ValueError', "Cannot specify '" + by + "' with 's'.");
      if (align === '=') throw err('ValueError', "'=' alignment not allowed in string format specifier");
      return pad(prec === undefined ? x : slice(x, null, prec, null), width, fill, align || '<');
    }
    let head = '', digits, rest = '', every = 3;
    let minus;
    if (kind === 'int' && 'bcdoxX'.includes(type)) {
      if (prec !== undefined) throw err('ValueError', 'Precision not allowed in integer format specifier');
      const v = big(x);
      if (type === 'c') {
        if (sign) throw err('ValueError', "Sign not allowed with integer format specifier 'c'");
        if (alt) throw err('ValueError', "Alternate form (#) not allowed with integer format specifier 'c'");
        if (by) throw err('ValueError', "Cannot specify '" + by + "' with 'c'.");
        if (v < 0n || v > 0x10ffffn) throw err('OverflowError', '%c arg not in range(0x110000)');
        return pad(character(v), width, fill, align || '<');
      }
      minus = v < 0n;
      const a = minus ? -v : v;
      const base = { b: 2, o: 8, x: 16, X: 16 }[type] || 10;
      if (base !== 10) {
        if (by === ',') throw err('ValueError', "Cannot specify ',' with '" + type + "'.");
        every = 4;
      }
      digits = a.toString(base);
      if (type === 'X') digits = digits.toUpperCase();
      if (alt && base !== 10) head = '0' + type;
    } else {
      if (type && !'eEfFgG%'.includes(type)) throw unknown();
      if (alt) throw refused("The '#' form of a float is not supported.");
      let v = dbl(x);
      if (type === '%') v *= 100;
      minus = isNeg(v);
      const low = type.toLowerCase();
      let body = floatForm(Math.abs(v), low === '%' ? 'f' : low, prec);
      if (type !== low) body = body.toUpperCase();
      const parts = /^(\d*)([\s\S]*)$/.exec(body);
      digits = parts[1];
      rest = parts[2] + (type === '%' ? '%' : '');
    }
    head = (minus ? '-' : sign === '+' || sign === ' ' ? sign : '') + head;
    if (by && digits) {
      if (fill === '0' && align === '=') while (head.length + group(digits, every, by).length + rest.length < width) digits = '0' + digits;
      digits = group(digits, every, by);
    }
    const body = digits + rest;
    if (align === '=') return head + pad(body, width - head.length, fill, '>');
    return pad(head + body, width, fill, align || '>');
  }

  // '...' % values
  function percent(f, values) {
    const one = !(values instanceof PyTuple);
    const list = one ? [values] : values;
    const mapping = values instanceof PyDict ? values : null;
    let at = 0;
    const next = () => {
      if (at >= list.length) throw err('TypeError', 'not enough arguments for format string');
      return list[at++];
    };
    const star = () => {
      const n = next();
      if (!isInt(n)) throw err('TypeError', '* wants int');
      return Number(raw(n));
    };
    let out = '';
    let i = 0;
    while (i < f.length) {
      const p = f.indexOf('%', i);
      if (p < 0) { out += f.slice(i); break; }
      out += f.slice(i, p);
      const m = /^%(?:\(([^()]*)\))?([-+ #0]*)(\*|\d+)?(\.(?:\*|\d*))?[hlL]?([\s\S])/u.exec(f.slice(p, p + 400));
      if (!m) throw err('ValueError', 'incomplete format');
      i = p + m[0].length;
      const c = m[5];
      if (c === '%') { out += '%'; continue; }
      let left = m[2].includes('-');
      let width = m[3] === '*' ? star() : Number(m[3] || 0);
      if (width < 0) { left = true; width = -width; }
      let prec = m[4] === undefined ? undefined : m[4] === '.*' ? Math.max(0, star()) : Number(m[4].slice(1) || 0);
      if (!'diuoxXeEfFgGcrsa'.includes(c)) throw err('ValueError', "unsupported format character '" + c + "' (0x" + c.codePointAt(0).toString(16) + ') at index ' + (i - 1));
      let v;
      if (m[1] !== undefined) {
        if (!mapping) throw err('TypeError', 'format requires a mapping');
        v = getitem(mapping, m[1]);
      } else v = next();
      let head = '', body;
      if ('rsa'.includes(c)) {
        if (c === 'a') throw refused("'%a' is not supported; use '%r'.");
        body = c === 'r' ? repr(v) : str(v);
        if (prec !== undefined) body = slice(body, null, prec, null);
      } else if (c === 'c') {
        if (typeof v === 'string' && len(v) === 1) body = v;
        else if (isInt(v)) body = character(big(v));
        else throw err('TypeError', '%c requires int or char');
      } else {
        const whole = 'diuoxX'.includes(c);
        if (!isNum(v) || whole && 'oxX'.includes(c) && !isInt(v)) {
          throw err('TypeError', whole ? '%' + c + ' format: ' + ('oxX'.includes(c) ? 'an integer' : 'a real number') + ' is required, not ' + typeName(v) : 'must be real number, not ' + typeName(v));
        }
        let minus;
        if (whole) {
          const n = v instanceof PyFloat ? BigInt(toInt(v)) : big(v);
          minus = n < 0n;
          body = (minus ? -n : n).toString(c === 'o' ? 8 : c === 'x' || c === 'X' ? 16 : 10);
          if (prec !== undefined) body = body.padStart(prec, '0');
          if (m[2].includes('#') && 'oxX'.includes(c)) head = '0' + c;
          if (c === 'X') body = body.toUpperCase();
        } else {
          if (m[2].includes('#')) throw refused("The '#' form of a float is not supported.");
          const n = dbl(v);
          minus = isNeg(n);
          body = floatForm(Math.abs(n), c.toLowerCase(), prec);
          if (c !== c.toLowerCase()) body = body.toUpperCase();
        }
        head = (minus ? '-' : m[2].includes('+') ? '+' : m[2].includes(' ') ? ' ' : '') + head;
        if (m[2].includes('0') && !left) body = body.padStart(width - head.length, '0');
      }
      out += pad(head + body, width, ' ', left ? '<' : '>');
    }
    if (at < list.length && !(one && (mapping || isList(values)))) throw err('TypeError', 'not all arguments converted during string formatting');
    return out;
  }

  // '...'.format(...)
  function strFormat(f, args, named) {
    let auto = 0;
    let manual = false;
    function value(name) {
      const first = /^[^.[]*/.exec(name)[0];
      let v;
      if (first === '' || /^\d+$/.test(first)) {
        if (first === '') {
          if (manual) throw err('ValueError', 'cannot switch from manual field specification to automatic field numbering');
        } else if (auto) throw err('ValueError', 'cannot switch from automatic field numbering to manual field specification');
        else manual = true;
        const i = first === '' ? auto++ : Number(first);
        if (i >= args.length) throw err('IndexError', 'Replacement index ' + i + ' out of range for positional args tuple');
        v = args[i];
      } else {
        v = named.find(first);
        if (v === undefined) throw missing(first);
      }
      let rest = name.slice(first.length);
      while (rest) {
        const m = /^(?:\.([^.[]+)|\[([^\]]+)\])/.exec(rest);
        if (!m) throw err('ValueError', "Only '.' or '[' may follow ']' in format field specifier");
        v = m[1] !== undefined ? getattr(v, m[1]) : getitem(v, /^\d+$/.test(m[2]) ? Number(m[2]) : m[2]);
        rest = rest.slice(m[0].length);
      }
      return v;
    }
    function run(text, depth) {
      if (depth > 1) throw err('ValueError', 'Max string recursion exceeded');
      let out = '';
      let i = 0;
      while (i < text.length) {
        const c = text[i];
        if (c !== '{' && c !== '}') { out += c; i++; continue; }
        if (text[i + 1] === c) { out += c; i += 2; continue; }
        if (c === '}') throw err('ValueError', "Single '}' encountered in format string");
        if (i + 1 >= text.length) throw err('ValueError', "Single '{' encountered in format string");
        let d = 1, j = i + 1, cut = -1;
        for (; j < text.length; j++) {
          const k = text[j];
          if (k === '[' && cut < 0) { while (j < text.length && text[j] !== ']') j++; continue; }
          if (k === '{') d++;
          else if (k === '}' && --d === 0) break;
          else if (k === ':' && d === 1 && cut < 0) cut = j;
        }
        if (j >= text.length) throw err('ValueError', "expected '}' before end of string");
        const field = text.slice(i + 1, cut < 0 ? j : cut);
        const m = /^([\s\S]*?)(?:!([\s\S]*))?$/.exec(field);
        if (m[2] !== undefined && m[2] !== 'r' && m[2] !== 's') throw m[2] === 'a' ? refused("'!a' is not supported; use '!r'.") : err('ValueError', 'Unknown conversion specifier ' + m[2]);
        let v = value(m[1]);
        if (m[2] === 'r') v = repr(v); else if (m[2] === 's') v = str(v);
        out += format(v, cut < 0 ? '' : run(text.slice(cut + 1, j), depth + 1));
        i = j + 1;
      }
      return out;
    }
    return run(f, 0);
  }

  // ---- Making values of the builtin types ----

  function toInt(x) {
    if (x instanceof PyFloat) {
      if (Number.isNaN(x.v)) throw err('ValueError', 'cannot convert float NaN to integer');
      if (!Number.isFinite(x.v)) throw err('OverflowError', 'cannot convert float infinity to integer');
      const n = Math.trunc(x.v);
      return n === 0 ? 0 : small(BigInt(n));
    }
    if (isInt(x)) return raw(x);
    return undefined;
  }
  const DIGITS = { 2: /^[01]+$/, 8: /^[0-7]+$/, 10: /^\d+$/, 16: /^[0-9a-f]+$/ };
  function parseInt_(text, base) {
    const bad = () => err('ValueError', 'invalid literal for int() with base ' + base + ': ' + reprText(text));
    let s = trim(text).toLowerCase();
    let minus = false;
    if (s[0] === '-' || s[0] === '+') { minus = s[0] === '-'; s = s.slice(1); }
    const prefix = { '0x': 16, '0o': 8, '0b': 2 }[s.slice(0, 2)];
    let b = base;
    if (base === 0) {
      b = prefix || 10;
      if (!prefix && /^0[0_]*[1-9]/.test(s)) throw bad();
    }
    if (prefix === b) s = s.slice(2).replace(/^_/, '');
    if (!s || /^_|__|_$/.test(s)) throw bad();
    s = s.replace(/_/g, '');
    if (DIGITS[b]) {
      if (!DIGITS[b].test(s)) throw bad();
      const v = small(BigInt((b === 10 ? '' : b === 16 ? '0x' : b === 8 ? '0o' : '0b') + s));
      return minus ? neg(v) : v;
    }
    let v = 0n;
    for (const c of s) {
      const d = /[0-9]/.test(c) ? Number(c) : /[a-z]/.test(c) ? c.charCodeAt(0) - 87 : 99;
      if (d >= b) throw bad();
      v = v * BigInt(b) + BigInt(d);
    }
    return small(minus ? -v : v);
  }
  function parseFloat_(text) {
    const s = trim(text).toLowerCase();
    const word = /^([+-]?)(inf|infinity|nan)$/.exec(s);
    if (word) return flt((word[1] === '-' ? -1 : 1) * (word[2] === 'nan' ? NaN : Infinity));
    if (!/^[+-]?(?:\d(?:_?\d)*\.?(?:\d(?:_?\d)*)?|\.\d(?:_?\d)*)(?:e[+-]?\d(?:_?\d)*)?$/.test(s)) throw err('ValueError', 'could not convert string to float: ' + reprText(text));
    return flt(Number(s.replace(/_/g, '')));
  }
  function character(v) {
    if (v < 0n || v > 0x10ffffn) throw err('ValueError', 'chr() arg not in range(0x110000)');
    return String.fromCodePoint(Number(v));
  }
  function update(d, other, kw) {
    if (other !== undefined && other !== d) {
      if (other instanceof PyDict) for (const [k, v] of other.map.values()) d.set(k, v);
      else {
        let i = 0;
        for (const p of iter(other)) {
          if (!(isArr(p) || typeof p === 'string')) throw err('TypeError', 'cannot convert dictionary update sequence element #' + i + ' to a sequence');
          const q = listOf(p);
          if (q.length !== 2) throw err('ValueError', 'dictionary update sequence element #' + i + ' has length ' + q.length + '; 2 is required');
          d.set(q[0], q[1]);
          i++;
        }
      }
    }
    if (kw) for (const [k, v] of kw.map.values()) d.set(k, v);
    return d;
  }

  const make = (t, sig, impl) => { t.make = bf(t.name, sig, impl); };
  make(T.int, "x=0, /, base=?", (x, base) => {
    if (base !== undefined) {
      if (typeof x !== 'string') throw err('TypeError', "int() can't convert non-string with explicit base");
      const b = index(base);
      if (b !== 0 && (b < 2 || b > 36)) throw err('ValueError', 'int() base must be >= 2 and <= 36, or 0');
      return parseInt_(x, b);
    }
    if (typeof x === 'string') return parseInt_(x, 10);
    const v = toInt(x);
    if (v === undefined) throw err('TypeError', "int() argument must be a string, a bytes-like object or a real number, not '" + typeName(x) + "'");
    return v;
  });
  make(T.float, 'x=0, /', (x) => {
    if (typeof x === 'string') return parseFloat_(x);
    if (!isNum(x)) throw err('TypeError', "float() argument must be a string or a real number, not '" + typeName(x) + "'");
    return x instanceof PyFloat ? x : flt(dbl(x));
  });
  make(T.str, "object=''", (x) => str(x));
  make(T.bool, 'x=False, /', (x) => bool(x));
  make(T.list, 'iterable=?, /', (x) => (x === undefined ? [] : listOf(x)));
  make(T.tuple, 'iterable=?, /', (x) => (x === undefined ? mkTuple([]) : x instanceof PyTuple ? x : mkTuple(listOf(x))));
  make(T.set, 'iterable=?, /', (x) => new PySet(x === undefined ? null : iter(x)));
  make(T.dict, 'mapping=?, /, **kwargs', (x, kw) => update(new PyDict(), x, kw));
  make(T.range, '*args', (args) => {
    if (args.length < 1 || args.length > 3) throw err('TypeError', 'range expected ' + (args.length ? 'at most 3 arguments, got ' + args.length : 'at least 1 argument, got 0'));
    const n = Array.from(args, (v) => index(v));
    if (n.length === 1) n.unshift(0);
    if (n.length === 2) n.push(1);
    if (n[2] === 0) throw err('ValueError', 'range() arg 3 must not be zero');
    if (!n.every(Number.isSafeInteger)) throw refused('A range of numbers this large is not supported.');
    return new PyRange(n[0], n[1], n[2]);
  });
  make(T.type, 'object, *args', (x, rest) => {
    if (rest.length) throw refused('Making a class with type(...) is not supported in ZestSSH Python scripts.');
    if (typeof x === 'object' && x !== null && !typeOf(x)) throw refused('type() of this object is not supported.');
    return typeOf(x) || T.function;
  });
  make(T.super, '*args', () => { throw refused('super(...) is supported only as super(), in a method.'); });
  make(T.staticmethod, 'function, /', (f) => new PyStatic(f));
  make(T.classmethod, 'function, /', (f) => new PyClassMethod(f));
  make(T.property, 'fget=None, fset=None', (get, set) => new PyProp(get, set));

  // ---- The methods of the builtin types: 'name(parameters)', the object first ----

  function methods(t, table, lacks) {
    for (const key of Object.keys(table)) {
      const v = table[key];
      const m = /^(\w+)\(([\s\S]*)\)$/.exec(key);
      if (m) t.d.set(m[1], bf(m[1], 'self, /' + (m[2] ? ', ' + m[2] : ''), v));
      else t.d.set(key, new PyProp(v));
    }
    if (lacks) t.lacks = new Set(lacks.split(' '));
  }
  methods(T.property, {
    'setter(f)': (p, f) => new PyProp(p.get, f),
    'getter(f)': (p, f) => new PyProp(f, p.set),
  }, 'deleter fget fset');
  const INTS = {
    'bit_length()': (x) => { const v = big(x); return v === 0n ? 0 : (v < 0n ? -v : v).toString(2).length; },
    'is_integer()': () => true,
    'conjugate()': (x) => raw(x),
    real: (x) => raw(x),
  };
  methods(T.int, INTS, 'to_bytes from_bytes as_integer_ratio bit_count imag numerator denominator');
  methods(T.float, {
    'is_integer()': (x) => Number.isInteger(x.v),
    'conjugate()': (x) => x,
    real: (x) => x,
  }, 'hex fromhex as_integer_ratio imag');

  const WS = '\\t-\\r\\x1c-\\x20\\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000';
  const START_WS = new RegExp('^[' + WS + ']+');
  const END_WS = new RegExp('[' + WS + ']+$');
  // (By hand from the right: a pattern anchored at the end is slow on long text.)
  const IS_WS = new RegExp('[' + WS + ']');
  function trimEnd(s) { let n = s.length; while (n > 0 && IS_WS.test(s[n - 1])) n--; return s.slice(0, n); }
  const trimStart = (s) => s.replace(START_WS, '');
  const trim = (s) => trimEnd(trimStart(s));
  function stripped(s, chars, start, end) {
    if (chars === null) return start ? (end ? trim(s) : trimStart(s)) : trimEnd(s);
    const set = new Set(needText(chars, 'strip arg'));
    const p = Array.from(s);
    let a = 0, b = p.length;
    if (start) while (a < b && set.has(p[a])) a++;
    if (end) while (b > a && set.has(p[b - 1])) b--;
    return p.slice(a, b).join('');
  }
  // Where [start:end] of [s] is, in JavaScript's own places; null where it starts past the end.
  function window_(s, start, end) {
    const p = points(s);
    if (start !== null && index(start) > p.length) return null;
    const [a, b] = bounds(start, end, null, p.length);
    if (b < a) return null;
    return typeof p === 'string' ? [a, b] : [p.slice(0, a).join('').length, p.slice(0, b).join('').length];
  }
  const place = (s, i) => (i < 0 || !SURROGATE.test(s) ? i : Array.from(s.slice(0, i)).length);
  function findIn(s, sub_, start, end, last) {
    needText(sub_, 'must be str, and it');
    const w = window_(s, start, end);
    if (!w) return -1;
    if (last) {
      const i = s.lastIndexOf(sub_, w[1] - sub_.length);
      return w[1] - sub_.length < w[0] || i < w[0] ? -1 : place(s, i);
    }
    const i = s.indexOf(sub_, w[0]);
    return i < 0 || i + sub_.length > w[1] ? -1 : place(s, i);
  }
  function found(i) {
    if (i < 0) throw err('ValueError', 'substring not found');
    return i;
  }
  function affix(s, what, start, end, name) {
    const list = what instanceof PyTuple ? Array.from(what) : [what];
    for (const x of list) if (typeof x !== 'string') throw err('TypeError', name + ' first arg must be str or a tuple of str, not ' + typeName(x));
    const w = window_(s, start, end);
    if (!w) return false;
    const t = s.slice(w[0], w[1]);
    return list.some((x) => (name === 'startswith' ? t.startsWith(x) : t.endsWith(x)));
  }
  function splitBy(s, sep, max) {
    if (sep === '') throw err('ValueError', 'empty separator');
    needText(sep, 'must be str or None, and it');
    if (max < 0) return s.split(sep);
    const out = [];
    let i = 0;
    while (out.length < max) {
      const j = s.indexOf(sep, i);
      if (j < 0) break;
      out.push(s.slice(i, j));
      i = j + sep.length;
    }
    out.push(s.slice(i));
    return out;
  }
  function rsplitBy(s, sep, max) {
    if (max < 0) return splitBy(s, sep, -1);
    if (sep === '') throw err('ValueError', 'empty separator');
    needText(sep, 'must be str or None, and it');
    const out = [];
    let e = s.length;
    while (out.length < max) {
      const j = e - sep.length < 0 ? -1 : s.lastIndexOf(sep, e - sep.length);
      if (j < 0) break;
      out.unshift(s.slice(j + sep.length, e));
      e = j;
    }
    out.unshift(s.slice(0, e));
    return out;
  }
  const RUN_WS = new RegExp('[' + WS + ']+');
  function splitWords(s, max) {
    let t = trimStart(s);
    if (max < 0) { t = trimEnd(t); return t ? t.split(RUN_WS) : []; }
    const out = [];
    while (t && out.length < max) {
      const m = RUN_WS.exec(t);
      if (!m) break;
      out.push(t.slice(0, m.index));
      t = t.slice(m.index + m[0].length);
    }
    if (t) out.push(out.length < max ? trimEnd(t) : t);
    return out;
  }
  function rsplitWords(s, max) {
    if (max < 0) return splitWords(s, -1);
    const out = [];
    let t = trimEnd(s);
    while (t && out.length < max) {
      let i = t.length;
      while (i > 0 && !IS_WS.test(t[i - 1])) i--;
      if (i === 0) break;
      out.unshift(t.slice(i));
      t = trimEnd(t.slice(0, i));
    }
    if (t) out.unshift(t);
    return out;
  }
  function splitLines(s, keep) {
    const out = [];
    const re = /\r\n|[\n\r\x0b\x0c\x1c-\x1e\x85\u2028\u2029]/g;
    let i = 0;
    for (let m; (m = re.exec(s));) {
      out.push(s.slice(i, keep ? re.lastIndex : m.index));
      i = re.lastIndex;
    }
    if (i < s.length) out.push(s.slice(i));
    return out;
  }
  const capital = (s) => { const p = Array.from(s); return p.length ? p[0].toUpperCase() + p.slice(1).join('').toLowerCase() : ''; };
  const one = (c, where) => { if (typeof c !== 'string' || len(c) !== 1) throw err('TypeError', where + ' must be a character'); return c; };
  function centered(s, w, c) {
    const n = w - len(s);
    if (n <= 0) return s;
    const left = Math.floor(n / 2) + (n & w & 1);
    return c.repeat(left) + s + c.repeat(n - left);
  }
  function replaced(s, a, b, max) {
    needText(a, 'replace() argument 1');
    needText(b, 'replace() argument 2');
    if (max < 0) return s.split(a === '' ? /(?:)/u : a).length && a === '' ? b + Array.from(s, (c) => c + b).join('') : s.split(a).join(b);
    if (a === '') {
      const p = Array.from(s);
      let out = '';
      for (let i = 0; i <= p.length; i++) out += (i < max ? b : '') + (p[i] || '');
      return out;
    }
    const parts = splitBy(s, a, max);
    return parts.join(b);
  }
  const SMALL = /[\p{Ll}]/u, LARGE = /[\p{Lu}\p{Lt}]/u;
  const is = (re) => (s) => re.test(s);
  methods(T.str, {
    'upper()': (s) => s.toUpperCase(),
    'lower()': (s) => s.toLowerCase(),
    'casefold()': (s) => {
      if (/[^\x00-\x7f]/.test(s)) throw refused('casefold() of text that is not plain ASCII is not supported; use lower().');
      return s.toLowerCase();
    },
    'capitalize()': capital,
    'swapcase()': (s) => Array.from(s, (c) => (LARGE.test(c) ? c.toLowerCase() : c.toUpperCase())).join(''),
    'title()': (s) => s.replace(/[\p{Lu}\p{Ll}\p{Lt}]+/gu, capital),
    'strip(chars=None, /)': (s, c) => stripped(s, c, true, true),
    'lstrip(chars=None, /)': (s, c) => stripped(s, c, true, false),
    'rstrip(chars=None, /)': (s, c) => stripped(s, c, false, true),
    'split(sep=None, maxsplit=-1)': (s, sep, n) => (sep === null ? splitWords(s, index(n)) : splitBy(s, sep, index(n))),
    'rsplit(sep=None, maxsplit=-1)': (s, sep, n) => (sep === null ? rsplitWords(s, index(n)) : rsplitBy(s, sep, index(n))),
    'splitlines(keepends=False)': (s, keep) => splitLines(s, bool(keep)),
    'join(iterable, /)': (s, items) => {
      if (!isArr(items) && (isNum(items) || items === null)) throw err('TypeError', 'can only join an iterable');
      const list = isArr(items) ? items : listOf(items);
      for (let i = 0; i < list.length; i++) if (typeof list[i] !== 'string') throw err('TypeError', 'sequence item ' + i + ': expected str instance, ' + typeName(list[i]) + ' found');
      return Array.from(list).join(s);
    },
    'replace(old, new, count=-1, /)': (s, a, b, n) => replaced(s, a, b, index(n)),
    'find(sub, start=None, end=None, /)': (s, x, a, b) => findIn(s, x, a, b, false),
    'rfind(sub, start=None, end=None, /)': (s, x, a, b) => findIn(s, x, a, b, true),
    'index(sub, start=None, end=None, /)': (s, x, a, b) => found(findIn(s, x, a, b, false)),
    'rindex(sub, start=None, end=None, /)': (s, x, a, b) => found(findIn(s, x, a, b, true)),
    'count(sub, start=None, end=None, /)': (s, x, a, b) => {
      needText(x, 'must be str, and it');
      const w = window_(s, a, b);
      if (!w) return 0;
      const t = s.slice(w[0], w[1]);
      return x === '' ? len(t) + 1 : t.split(x).length - 1;
    },
    'startswith(prefix, start=None, end=None, /)': (s, x, a, b) => affix(s, x, a, b, 'startswith'),
    'endswith(suffix, start=None, end=None, /)': (s, x, a, b) => affix(s, x, a, b, 'endswith'),
    'removeprefix(prefix, /)': (s, x) => (s.startsWith(needText(x, 'removeprefix() argument')) ? s.slice(x.length) : s),
    'removesuffix(suffix, /)': (s, x) => (x !== '' && s.endsWith(needText(x, 'removesuffix() argument')) ? s.slice(0, -x.length) : s),
    'partition(sep, /)': (s, x) => { const p = splitBy(s, x, 1); return mkTuple(p.length < 2 ? [s, '', ''] : [p[0], x, p[1]]); },
    'rpartition(sep, /)': (s, x) => { const p = rsplitBy(s, x, 1); return mkTuple(p.length < 2 ? ['', '', s] : [p[0], x, p[1]]); },
    "ljust(width, fillchar=' ', /)": (s, w, c) => pad(s, index(w), one(c, 'The fill character'), '<'),
    "rjust(width, fillchar=' ', /)": (s, w, c) => pad(s, index(w), one(c, 'The fill character'), '>'),
    "center(width, fillchar=' ', /)": (s, w, c) => centered(s, index(w), one(c, 'The fill character')),
    'zfill(width, /)': (s, w) => { const m = /^[+-]?/.exec(s)[0]; return m + pad(s.slice(m.length), index(w) - m.length, '0', '>'); },
    'expandtabs(tabsize=8)': (s, n) => {
      const size = index(n);
      let col = 0;
      let out = '';
      for (const c of s) {
        if (c === '\t') { const k = size > 0 ? size - (col % size) : 0; out += ' '.repeat(k); col += k; }
        else { out += c; col = c === '\n' || c === '\r' ? 0 : col + 1; }
      }
      return out;
    },
    'format(*args, **kwargs)': strFormat,
    'isdigit()': is(/^[\p{Nd}\u00b2\u00b3\u00b9\u2070\u2074-\u2079\u2080-\u2089\u1369-\u1371\u19da\u2460-\u2468\u2474-\u247c\u2488-\u2490\u24ea\u24f5-\u24fd\u24ff\u2776-\u277e\u2780-\u2788\u278a-\u2792\u{10a40}-\u{10a43}\u{10e60}-\u{10e68}\u{11052}-\u{1105a}\u{1f100}-\u{1f10a}]+$/u),
    'isdecimal()': is(/^\p{Nd}+$/u),
    'isnumeric()': is(/^\p{N}+$/u),
    'isalpha()': is(/^\p{L}+$/u),
    'isalnum()': is(/^[\p{L}\p{N}]+$/u),
    'isascii()': is(/^[\x00-\x7f]*$/),
    'isspace()': is(new RegExp('^[' + WS + ']+$')),
    'isupper()': (s) => LARGE.test(s) && !SMALL.test(s),
    'islower()': (s) => SMALL.test(s) && !LARGE.test(s),
    'istitle()': (s) => /[\p{Lu}\p{Ll}\p{Lt}]/u.test(s) && s.replace(/[\p{Lu}\p{Ll}\p{Lt}]+/gu, capital) === s,
  }, 'encode translate maketrans isidentifier isprintable format_map');

  // The order of Python's sort: stable, and only `<` is asked, of the later one first.
  function merged(k) {
    if (k.length < 2) return k;
    const half = k.length >> 1;
    const x = merged(k.slice(0, half)), y = merged(k.slice(half));
    const out = [];
    let i = 0, j = 0;
    while (i < x.length && j < y.length) out.push(lt(y[j][0], x[i][0]) ? y[j++] : x[i++]);
    while (i < x.length) out.push(x[i++]);
    while (j < y.length) out.push(y[j++]);
    return out;
  }
  function sorted(items, key, reverse) {
    const k = items.map((x) => [key === null ? x : call(key, [x]), x]);
    const rev = bool(reverse);
    if (rev) k.reverse();
    const s = merged(k);
    if (rev) s.reverse();
    return s.map((e) => e[1]);
  }
  function where(items, x, start, end, name) {
    const [a, b] = bounds(start, end, null, items.length);
    for (let i = a; i < b; i++) if (eq(items[i], x)) return i;
    throw err('ValueError', name === 'list' ? repr(x) + ' is not in list' : 'tuple.index(x): x not in tuple');
  }
  const countOf = (l, x) => { let n = 0; for (const y of l) if (eq(y, x)) n++; return n; };
  methods(T.list, {
    'append(object, /)': (l, x) => { l.push(x); },
    'extend(iterable, /)': (l, x) => { for (const y of x === l ? Array.from(l) : iter(x)) l.push(y); },
    'insert(index, object, /)': (l, i, x) => { l.splice(bounds(i, null, null, l.length)[0], 0, x); },
    'remove(value, /)': (l, x) => {
      const i = l.findIndex((y) => eq(y, x));
      if (i < 0) throw err('ValueError', 'list.remove(x): x not in list');
      l.splice(i, 1);
    },
    'pop(index=-1, /)': (l, i) => {
      if (!l.length) throw err('IndexError', 'pop from empty list');
      return l.splice(at(index(i), l.length, 'pop'), 1)[0];
    },
    'clear()': (l) => { l.length = 0; },
    'index(value, start=None, stop=None, /)': (l, x, a, b) => where(l, x, a, b, 'list'),
    'count(value, /)': countOf,
    'sort(*, key=None, reverse=False)': (l, key, rev) => { sorted(Array.from(l), key, rev).forEach((x, i) => { l[i] = x; }); },
    'reverse()': (l) => { l.reverse(); },
    'copy()': (l) => Array.from(l),
  });
  methods(T.tuple, {
    'index(value, start=None, stop=None, /)': (l, x, a, b) => where(l, x, a, b, 'tuple'),
    'count(value, /)': countOf,
  });
  methods(T.dict, {
    'get(key, default=None, /)': (d, k, v) => { const x = d.find(k); return x === undefined ? v : x; },
    'keys()': (d) => new PyView(d, 'keys'),
    'values()': (d) => new PyView(d, 'values'),
    'items()': (d) => new PyView(d, 'items'),
    'update(other=?, /, **kwargs)': (d, o, kw) => { update(d, o, kw); },
    'pop(key, default=?, /)': (d, k, v) => {
      const x = d.take(k);
      if (x !== undefined) return x;
      if (v === undefined) throw missing(k);
      return v;
    },
    'popitem()': (d) => {
      let last;
      for (const e of d.map.values()) last = e;
      if (!last) throw say(new PyExc(X.KeyError, ['popitem(): dictionary is empty']));
      d.take(last[0]);
      return mkTuple([last[0], last[1]]);
    },
    'setdefault(key, default=None, /)': (d, k, v) => { const x = d.find(k); if (x !== undefined) return x; d.set(k, v); return v; },
    'clear()': (d) => { d.map.clear(); },
    'copy()': (d) => new PyDict(d.map.values()),
  });
  T.dict.d.set('fromkeys', new PyStatic(bf('fromkeys', 'iterable, value=None, /', (keys, v) => { const d = new PyDict(); for (const k of iter(keys)) d.set(k, v); return d; })));
  const asSet = (x) => (x instanceof PySet ? x : new PySet(iter(x)));
  methods(T.set, {
    'add(elem, /)': (s, x) => { s.add(x); },
    'discard(elem, /)': (s, x) => { s.drop(x); },
    'remove(elem, /)': (s, x) => { if (!s.drop(x)) throw missing(x); },
    'pop()': (s) => {
      for (const x of s.map.values()) { s.drop(x); return x; }
      throw say(new PyExc(X.KeyError, ['pop from an empty set']));
    },
    'clear()': (s) => { s.map.clear(); },
    'copy()': (s) => new PySet(s),
    'union(*others)': (s, o) => { const r = new PySet(s); for (const y of o) for (const x of iter(y)) r.add(x); return r; },
    'update(*others)': (s, o) => { for (const y of o) for (const x of asSet(y)) s.add(x); },
    'intersection(*others)': (s, o) => o.reduce((r, y) => bitAnd(r, asSet(y)), new PySet(s)),
    'difference(*others)': (s, o) => o.reduce((r, y) => sub(r, asSet(y)), new PySet(s)),
    'symmetric_difference(other, /)': (s, o) => bitXor(s, asSet(o)),
    'intersection_update(*others)': (s, o) => { s.map = o.reduce((r, y) => bitAnd(r, asSet(y)), new PySet(s)).map; },
    'difference_update(*others)': (s, o) => { s.map = o.reduce((r, y) => sub(r, asSet(y)), new PySet(s)).map; },
    'issubset(other, /)': (s, o) => subset(s, asSet(o)),
    'issuperset(other, /)': (s, o) => subset(asSet(o), s),
    'isdisjoint(other, /)': (s, o) => { const t = asSet(o); for (const k of s.map.keys()) if (t.map.has(k)) return false; return true; },
  }, 'symmetric_difference_update');
  methods(T.range, { start: (r) => r.start, stop: (r) => r.stop, step: (r) => r.step }, 'index count');

  // Exceptions: what they were made with is what they say.
  const says = (e) => (e.args.length === 0 ? '' : e.args.length === 1 ? str(e.args[0]) : repr(mkTuple(Array.from(e.args))));
  methods(X.BaseException, {
    '__init__(*args)': (e, args) => { e.args = Array.from(args); },
    '__str__()': says,
  }, 'with_traceback add_note __traceback__ __context__ __suppress_context__ __notes__');
  methods(X.KeyError, { '__str__()': (e) => (e.args.length === 1 ? repr(e.args[0]) : says(e)) });
  const nth = (e, i) => (e.args.length > 1 && e.args[i] !== undefined ? e.args[i] : null);
  methods(X.OSError, {
    '__str__()': (e) => (e.args.length < 2 || e.args.length > 3 ? says(e) : '[Errno ' + str(e.args[0]) + '] ' + str(e.args[1]) + (e.args.length > 2 ? ': ' + repr(e.args[2]) : '')),
    errno: (e) => nth(e, 0),
    strerror: (e) => nth(e, 1),
    filename: (e) => nth(e, 2),
  });
  methods(X.SystemExit, { code: (e) => (e.args.length ? (e.args.length === 1 ? e.args[0] : mkTuple(Array.from(e.args))) : null) });
  methods(X.StopIteration, { value: (e) => (e.args.length ? e.args[0] : null) });

  // ---- The builtin functions ----

  const b = Object.create(null);
  for (const n of ['object', 'int', 'float', 'str', 'bool', 'list', 'tuple', 'dict', 'set', 'range', 'type', 'super', 'staticmethod', 'classmethod', 'property']) b[n] = T[n];
  for (const n of Object.keys(X)) if (n !== 'ScriptError' && n !== 'UnsupportedOperation' && n !== 'JSONDecodeError') b[n] = X[n];
  b.IOError = b.EnvironmentError = X.OSError;
  b.__name__ = '__main__';
  function functions(into, table) {
    for (const key of Object.keys(table)) {
      const m = /^(\w+)\(([\s\S]*)\)$/.exec(key);
      if (m) into[m[1]] = bf(m[1], m[2], table[key]); else into[key] = table[key];
    }
    return into;
  }
  const nextOf = (it) => { const r = it.next(); return r.done ? undefined : r.value; };
  // One step of any iterable, kept between steps.
  function walker(x) {
    if (x instanceof PyIter) return x.it;
    if (x instanceof PyObject && special(x, '__next__')) return stepping(x);
    return iter(x)[Symbol.iterator]();
  }
  const made = (kind, next) => new PyIter(kind, { next: () => { const v = next(); return v === undefined ? { done: true, value: undefined } : { done: false, value: v }; } });
  function best(name, args, key, dflt, better) {
    let items = args;
    if (args.length === 1) items = listOf(args[0]);
    else if (args.length === 0) throw err('TypeError', name + ' expected at least 1 argument, got 0');
    else if (dflt !== undefined) throw err('TypeError', 'Cannot specify a default for ' + name + '() with multiple positional arguments');
    if (items.length === 0) {
      if (dflt !== undefined) return dflt;
      throw err('ValueError', name + '() iterable argument is empty');
    }
    let top = items[0];
    let k = key === null ? top : call(key, [top]);
    for (let i = 1; i < items.length; i++) {
      const c = key === null ? items[i] : call(key, [items[i]]);
      if (better(c, k)) { top = items[i]; k = c; }
    }
    return top;
  }
  function roundTo(x, n) {
    if (n === null) {
      if (isInt(x)) return raw(x);
      toInt(x);
      const q = small(scaled(Math.abs(x.v), 0));
      return x.v < 0 ? neg(q) : q;
    }
    const d = index(n);
    if (isInt(x)) {
      if (d >= 0) return raw(x);
      const p = 10n ** BigInt(-d);
      const v = big(x);
      const a = v < 0n ? -v : v;
      let q = a / p;
      const r = (a % p) * 2n;
      if (r > p || r === p && q % 2n === 1n) q += 1n;
      return small((v < 0n ? -q : q) * p);
    }
    if (!Number.isFinite(x.v) || d > 330) return x;
    if (d < -310) return flt(x.v < 0 ? -0 : 0);
    const v = Number(scaled(Math.abs(x.v), d) + 'e' + -d);
    if (!Number.isFinite(v)) throw err('OverflowError', 'rounded value too large to represent');
    return flt(isNeg(x.v) ? -v : v);
  }
  function classOf(c, where) {
    if (c instanceof PyTuple) return Array.from(c).flatMap((x) => classOf(x, where));
    if (!(c instanceof PyClass)) throw err('TypeError', where + ' must be a type, a tuple of types, or a union');
    return [c];
  }
  const attributeGone = (e) => { if (!(e instanceof PyExc && isSub(e.cls, X.AttributeError))) throw e; };
  const radix = (x, base, head) => { const v = typeof x === 'number' || typeof x === 'bigint' || typeof x === 'boolean' ? big(x) : BigInt(index(x)); return (v < 0n ? '-' : '') + head + (v < 0n ? -v : v).toString(base); };

  functions(b, {
    'print(*args, sep=None, end=None, file=None, flush=False)': (args, sep, end, file) => {
      const word = (x, d, n) => (x === null ? d : needText(x, n));
      const t = Array.from(args, str).join(word(sep, ' ', 'sep')) + word(end, '\n', 'end');
      if (file === null || file instanceof PyStd) put(t);
      else callMethod(file, 'write', [t]);
    },
    'len(obj, /)': len,
    'repr(obj, /)': repr,
    "format(value, format_spec='', /)": (x, spec) => format(x, needText(spec, 'format() argument 2')),
    'abs(x, /)': (x) => {
      if (isInt(x)) return raw(x) < 0 ? neg(x) : raw(x);
      if (x instanceof PyFloat) return flt(Math.abs(x.v));
      if (x instanceof PyDelta) return x.us < 0 ? new PyDelta(-x.us) : x;
      throw err('TypeError', "bad operand type for abs(): '" + typeName(x) + "'");
    },
    'round(number, ndigits=None)': (x, n) => {
      if (!isNum(x)) throw err('TypeError', "type " + typeName(x) + " doesn't define __round__ method");
      return roundTo(x, n);
    },
    'divmod(x, y, /)': (x, y) => {
      const r = divmod_('divmod', x, y);
      if (!r || r.length < 2) throw err('TypeError', "unsupported operand type(s) for divmod(): '" + typeName(x) + "' and '" + typeName(y) + "'");
      return mkTuple(r);
    },
    'pow(base, exp, mod=None)': (x, y, m) => {
      if (m === null) return pow(x, y);
      if (!isInt(x) || !isInt(y) || !isInt(m)) throw err('TypeError', 'pow() 3rd argument not allowed unless all arguments are integers');
      let e = big(y);
      const n = big(m);
      if (n === 0n) throw err('ValueError', 'pow() 3rd argument cannot be 0');
      if (e < 0n) throw refused('pow() with a negative power and a modulus is not supported.');
      let r = 1n, base = big(x) % n;
      for (; e > 0n; e >>= 1n) { if (e & 1n) r = r * base % n; base = base * base % n; }
      return mod(small(r % n), small(n));
    },
    'sum(iterable, /, start=0)': (items, start) => {
      if (typeof start === 'string') throw err('TypeError', "sum() can't sum strings [use ''.join(seq) instead]");
      let total = start;
      let c = 0;
      // (Floats are added with what each step loses kept, as Python 3.12 does.)
      for (const x of iter(items)) {
        if (total instanceof PyFloat && x instanceof PyFloat) {
          const t = total.v + x.v;
          c += Math.abs(total.v) >= Math.abs(x.v) ? total.v - t + x.v : x.v - t + total.v;
          total = flt(t);
        } else if (total instanceof PyFloat && isInt(x)) total = flt(total.v + dbl(x));
        else {
          if (c && Number.isFinite(c)) total = flt(total.v + c);
          c = 0;
          total = add(total, x);
        }
      }
      return c && Number.isFinite(c) ? flt(total.v + c) : total;
    },
    'min(*args, key=None, default=?)': (args, key, d) => best('min', args, key, d, (x, y) => lt(x, y)),
    'max(*args, key=None, default=?)': (args, key, d) => best('max', args, key, d, (x, y) => order('>', x, y)),
    'any(iterable, /)': (x) => { for (const y of iter(x)) if (bool(y)) return true; return false; },
    'all(iterable, /)': (x) => { for (const y of iter(x)) if (!bool(y)) return false; return true; },
    'sorted(iterable, /, *, key=None, reverse=False)': (x, key, rev) => sorted(listOf(x), key, rev),
    'enumerate(iterable, start=0)': (x, start) => {
      const it = walker(x);
      let n = start;
      return made('enumerate', () => { const v = nextOf(it); if (v === undefined) return v; const i = n; n = add(n, 1); return mkTuple([i, v]); });
    },
    'zip(*iterables, strict=False)': (list, strict) => {
      const its = Array.from(list, walker);
      let done = its.length === 0;
      return made('zip', () => {
        if (done) return undefined;
        const row = [];
        for (let i = 0; i < its.length; i++) {
          const v = nextOf(its[i]);
          if (v === undefined) {
            done = true;
            if (bool(strict) && (i > 0 || its.slice(1).some((it) => nextOf(it) !== undefined))) throw err('ValueError', 'zip() arguments have different lengths');
            return undefined;
          }
          row.push(v);
        }
        return mkTuple(row);
      });
    },
    'map(function, *iterables)': (f, list) => {
      if (!list.length) throw err('TypeError', 'map() must have at least two arguments.');
      const its = Array.from(list, walker);
      return made('map', () => {
        const args = [];
        for (const it of its) { const v = nextOf(it); if (v === undefined) return undefined; args.push(v); }
        return call(f, args);
      });
    },
    'filter(function, iterable, /)': (f, x) => {
      const it = walker(x);
      return made('filter', () => { for (let v; (v = nextOf(it)) !== undefined;) if (bool(f === null ? v : call(f, [v]))) return v; return undefined; });
    },
    'reversed(sequence, /)': (x) => {
      let items = x;
      if (x instanceof PyDict || x instanceof PyView || x instanceof PyRange) items = listOf(x);
      else if (typeof x === 'string') items = Array.from(x);
      else if (!isArr(x)) throw err('TypeError', "'" + typeName(x) + "' object is not reversible");
      let i = items.length;
      return made('list_reverseiterator', () => (--i >= 0 ? items[i] : undefined));
    },
    'iter(object, sentinel=?, /)': (x, end) => {
      if (end !== undefined) return made('callable_iterator', () => { const v = call(x, []); return eq(v, end) ? undefined : v; });
      if (x instanceof PyIter || x instanceof PyFile || special(x, '__next__')) return x;
      return new PyIter(typeName(x) + '_iterator', iter(x)[Symbol.iterator]());
    },
    'next(iterator, default=?, /)': (x, d) => {
      let it;
      if (x instanceof PyIter) it = x.it;
      else if (x instanceof PyFile) it = x[Symbol.iterator]();
      else if (special(x, '__next__')) {
        if (d === undefined) return call(special(x, '__next__'), [x]);
        it = stepping(x);
      } else throw err('TypeError', "'" + typeName(x) + "' object is not an iterator");
      const v = nextOf(it);
      if (v !== undefined) return v;
      if (d === undefined) throw err('StopIteration');
      return d;
    },
    'chr(i, /)': (i) => character(big(index(i))),
    'ord(c, /)': (c) => {
      if (typeof c !== 'string') throw err('TypeError', 'ord() expected string of length 1, but ' + typeName(c) + ' found');
      if (len(c) !== 1) throw err('TypeError', 'ord() expected a character, but string of length ' + len(c) + ' found');
      return c.codePointAt(0);
    },
    'hex(number, /)': (x) => radix(x, 16, '0x'),
    'bin(number, /)': (x) => radix(x, 2, '0b'),
    'oct(number, /)': (x) => radix(x, 8, '0o'),
    'isinstance(obj, class_or_tuple, /)': (x, c) => { const t = typeOf(x); return classOf(c, 'isinstance() arg 2').some((k) => (t ? isSub(t, k) : k === T.object)); },
    'issubclass(cls, class_or_tuple, /)': (x, c) => {
      if (!(x instanceof PyClass)) throw err('TypeError', 'issubclass() arg 1 must be a class');
      return classOf(c, 'issubclass() arg 2').some((k) => isSub(x, k));
    },
    'callable(obj, /)': (x) => typeof x === 'function' || x instanceof BoundMethod || x instanceof PyClass || x instanceof ForeignFn || !!special(x, '__call__'),
    'getattr(object, name, default=?, /)': (x, name, d) => {
      needText(name, 'attribute name');
      if (d === undefined) return getattr(x, name);
      try { return getattr(x, name); } catch (e) { attributeGone(e); return d; }
    },
    'hasattr(object, name, /)': (x, name) => {
      needText(name, 'attribute name');
      try { getattr(x, name); return true; } catch (e) { attributeGone(e); return false; }
    },
    'setattr(object, name, value, /)': (x, name, v) => { setattr(x, needText(name, 'attribute name'), v); },
    "open(file, mode='r', buffering=-1, encoding=None, errors=None, newline=None)": (path, mode, buffering, encoding, errors, newline) => {
      if (typeof path !== 'string') throw err('TypeError', 'open() takes the path of a file as text');
      if (typeof mode !== 'string' || !/^[rwa]t?$|^t[rwa]$/.test(mode)) {
        if (typeof mode === 'string' && /^[rwaxbt+]{1,3}$/.test(mode)) throw refused("open() with mode '" + mode + "' is not supported; r, w and a (text) are.");
        throw err('ValueError', 'invalid mode: ' + repr(mode));
      }
      if (errors !== null && errors !== 'strict') throw refused('open(errors=...) is not supported.');
      if (newline !== null && newline !== '' && newline !== '\n') throw refused('open(newline=...) with this value is not supported.');
      const enc = encoding === null ? 'utf-8' : needText(encoding, 'open() argument encoding').toLowerCase().replace(/_/g, '-');
      if (!['utf-8', 'utf8', 'ascii', 'us-ascii'].includes(enc)) throw refused("open() with encoding '" + encoding + "' is not supported; utf-8 is.");
      return new PyFile(path, mode.replace('t', ''), newline, enc.includes('ascii'));
    },
  });

  // ---- Printing and files ----

  const log = console.log.bind(console);
  let pending = '';
  function put(t) {
    pending += t;
    const at = pending.lastIndexOf('\n');
    if (at < 0) return;
    const lines = pending.slice(0, at).split('\n');
    pending = pending.slice(at + 1);
    for (const l of lines) log(l);
  }
  const openFiles = new Set();
  function flush() {
    for (const f of Array.from(openFiles)) f.flush();
    if (pending) { const t = pending; pending = ''; log(t); }
  }
  class PyStd extends Py {}
  kindOf(PyStd, new PyClass('TextIOWrapper', T.object));
  methods(PyStd.prototype.t, {
    'write(s, /)': (f, s) => { put(needText(s, 'write() argument')); return len(s); },
    'flush()': () => null,
  }, 'read readline readlines writelines isatty encoding fileno close buffer');

  function files(name, args, path) {
    try {
      return __callHost(name, args);
    } catch (e) {
      const kind = e && e.code === 'not_found' ? 'FileNotFoundError' : e && e.code === 'permission_denied' ? 'PermissionError' : null;
      if (!kind) throw e;
      throw say(new PyExc(X[kind], kind === 'FileNotFoundError' ? [2, 'No such file or directory', path] : [String(e.message)]));
    }
  }
  class PyFile extends Py {
    constructor(path, mode, newline, ascii) {
      super();
      this.path = path; this.mode = mode; this.ascii = ascii; this.closed = false; this.out = ''; this.at = 0; this.text = '';
      if (mode === 'r') {
        this.text = files('fso.readText', { path }, path);
        if (this.text.includes('\ufffd')) throw say(new PyExc(X.UnicodeDecodeError, ['the file is not UTF-8 text']));
        if (ascii && /[^\x00-\x7f]/.test(this.text)) throw say(new PyExc(X.UnicodeDecodeError, ['the file is not ASCII text']));
        if (newline === null) this.text = this.text.replace(/\r\n?/g, '\n');
      } else if (mode === 'w') files('fso.writeText', { path, text: '', append: false, createParents: false }, path);
      else files('fso.writeText', { path, text: '', append: true, createParents: false }, path);
      openFiles.add(this);
    }
    check(mode) {
      if (this.closed) throw err('ValueError', 'I/O operation on closed file.');
      if (mode === 'r' && this.mode !== 'r') throw err('UnsupportedOperation', 'not readable');
      if (mode === 'w' && this.mode === 'r') throw err('UnsupportedOperation', 'not writable');
    }
    line() {
      const i = this.text.indexOf('\n', this.at);
      const end = i < 0 ? this.text.length : i + 1;
      const l = this.text.slice(this.at, end);
      this.at = end;
      return l;
    }
    write(s) {
      this.check('w');
      needText(s, 'write() argument');
      if (this.ascii && /[^\x00-\x7f]/.test(s)) throw say(new PyExc(X.UnicodeEncodeError, ["'ascii' codec can't encode this text"]));
      this.out += s;
      if (this.out.length > 65536) this.flush();
      return len(s);
    }
    flush() {
      if (!this.out) return;
      const text = this.out;
      this.out = '';
      files('fso.writeText', { path: this.path, text, append: true, createParents: false }, this.path);
    }
    close() {
      if (this.closed) return;
      this.flush();
      this.closed = true;
      openFiles.delete(this);
    }
    [Symbol.iterator]() {
      return { next: () => { this.check('r'); const l = this.line(); return l ? { done: false, value: l } : { done: true, value: undefined }; } };
    }
  }
  const FILE = new PyClass('TextIOWrapper', T.object);
  kindOf(PyFile, FILE);
  methods(FILE, {
    'read(size=-1, /)': (f, n) => {
      f.check('r');
      const size = n === null ? -1 : index(n);
      const rest = f.text.slice(f.at);
      const t = size < 0 ? rest : slice(rest, null, size, null);
      f.at += t.length;
      return t;
    },
    'readline()': (f) => { f.check('r'); return f.line(); },
    'readlines()': (f) => { f.check('r'); return Array.from(f); },
    'write(s, /)': (f, s) => f.write(s),
    'writelines(lines, /)': (f, lines) => { for (const l of iter(lines)) f.write(l); },
    'flush()': (f) => { f.check(); f.flush(); },
    'close()': (f) => { f.close(); },
    'readable()': (f) => { f.check(); return f.mode === 'r'; },
    'writable()': (f) => { f.check(); return f.mode !== 'r'; },
    closed: (f) => f.closed,
    name: (f) => f.path,
    mode: (f) => f.mode,
  }, 'seek tell truncate fileno isatty encoding buffer newlines detach');

  // ---- Modules ----

  const modules = Object.create(null);
  function module(name, table, lacks) {
    const m = new PyModule(name, functions(Object.create(null), table));
    m.d.__name__ = name;
    if (lacks) m.lacks = new Set(lacks.split(' '));
    modules[name] = m;
    return m;
  }

  // math: always a float, but for what counts.
  const real = (x) => { if (!isNum(x)) throw err('TypeError', 'must be real number, not ' + typeName(x)); return dbl(x); };
  function mathFn(f) {
    return (x) => {
      const v = real(x);
      const r = f(v);
      if (Number.isNaN(r) && !Number.isNaN(v)) throw err('ValueError', 'math domain error');
      if (!Number.isFinite(r) && Number.isFinite(v)) throw f === Math.exp || f === Math.expm1 || f === Math.sinh || f === Math.cosh ? err('OverflowError', 'math range error') : err('ValueError', 'math domain error');
      return flt(r);
    };
  }
  const gcd = (x, y) => { x = x < 0n ? -x : x; y = y < 0n ? -y : y; while (y) [x, y] = [y, x % y]; return x; };
  const wholeArg = (x) => { index(x); return big(x); };
  const wholeOf = (f) => (x) => { if (isInt(x)) return raw(x); if (!(x instanceof PyFloat)) throw err('TypeError', 'must be real number, not ' + typeName(x)); return toInt(Number.isFinite(x.v) ? flt(f(x.v)) : x); };
  const logOf = (f) => {
    const log = mathFn(f);
    return (x) => {
      if (typeof x === 'bigint' && !Number.isFinite(Number(x))) throw refused('The logarithm of a whole number this large is not supported.');
      return log(x);
    };
  };
  const ln = logOf(Math.log);
  // C's pow, which answers and fails in other cases than ** does.
  function mathPow(x, y) {
    if (y === 0 || x === 1 || x === -1 && Math.abs(y) === Infinity) return 1;
    const v = Math.pow(x, y);
    if (Number.isFinite(x) && Number.isFinite(y) && !Number.isFinite(v)) throw Number.isNaN(v) || x === 0 ? err('ValueError', 'math domain error') : err('OverflowError', 'math range error');
    return v;
  }
  // The length of a line, rounded once from its exact value.
  function hypot(list) {
    if (list.some((v) => Math.abs(v) === Infinity)) return Infinity;
    if (list.some((v) => Number.isNaN(v))) return NaN;
    const all = list.map(ratio);
    const under = all.reduce((x, [, d]) => (d > x ? d : x), 1n);
    let sum = 0n;
    for (const [n, d] of all) { const v = n * (under / d); sum += v * v; }
    if (sum === 0n) return 0;
    // Its root to 60 bits and more, with what is left of it told by the last.
    const by = BigInt(Math.max(0, 62 - (sum.toString(2).length >> 1)));
    const s = sum << 2n * by;
    let r = isqrt(s);
    if (r * r !== s) r = r << 1n | 1n; else r <<= 1n;
    const by2 = under << by + 1n;
    return r >= (2n ** 1024n - 2n ** 970n) * by2 ? Infinity : bigRatio(r, by2);
  }
  function isqrt(v) {
    if (v < 2n) return v;
    let r = 1n << BigInt((v.toString(2).length + 1) >> 1);
    for (;;) { const s = (r + v / r) >> 1n; if (s >= r) return r; r = s; }
  }
  const mathTable = {
    pi: flt(Math.PI), e: flt(Math.E), tau: flt(2 * Math.PI), inf: flt(Infinity), nan: flt(NaN),
    'floor(x, /)': wholeOf(Math.floor),
    'ceil(x, /)': wholeOf(Math.ceil),
    'trunc(x, /)': wholeOf(Math.trunc),
    'pow(x, y, /)': (x, y) => flt(mathPow(real(x), real(y))),
    'log(x, base=?, /)': (x, base) => {
      if (base === undefined) return ln(x);
      return truediv(ln(x), ln(base));
    },
    'fmod(x, y, /)': (x, y) => { const r = real(x) % real(y); if (Number.isNaN(r) && !Number.isNaN(real(x)) && !Number.isNaN(real(y))) throw err('ValueError', 'math domain error'); return flt(r); },
    'modf(x, /)': (x) => { const v = real(x); const i = Math.trunc(v); const part = Number.isNaN(v) ? v : Number.isFinite(v) ? Math.abs(v - i) : 0; return mkTuple([flt(isNeg(v) ? -part : part), flt(i)]); },
    'hypot(*coordinates)': (c) => flt(hypot(Array.from(c, real))),
    'atan2(y, x, /)': (y, x) => flt(Math.atan2(real(y), real(x))),
    'copysign(x, y, /)': (x, y) => flt(isNeg(real(y)) ? -Math.abs(real(x)) : Math.abs(real(x))),
    'degrees(x, /)': (x) => flt(real(x) * (180 / Math.PI)),
    'radians(x, /)': (x) => flt(real(x) * (Math.PI / 180)),
    'isnan(x, /)': (x) => Number.isNaN(real(x)),
    'isinf(x, /)': (x) => Math.abs(real(x)) === Infinity,
    'isfinite(x, /)': (x) => Number.isFinite(real(x)),
    'isclose(a, b, *, rel_tol=1e-9, abs_tol=0)': (x, y, r, t) => {
      const p = real(x), q = real(y), near = real(r), off = real(t);
      if (near < 0 || off < 0) throw err('ValueError', 'tolerances must be non-negative');
      if (p === q) return true;
      if (!Number.isFinite(p) || !Number.isFinite(q)) return false;
      const d = Math.abs(p - q);
      return d <= Math.abs(near * q) || d <= Math.abs(near * p) || d <= off;
    },
    'gcd(*integers)': (list) => small(Array.from(list, wholeArg).reduce(gcd, 0n)),
    'lcm(*integers)': (list) => small(Array.from(list, wholeArg).reduce((x, y) => { const v = x && y ? x / gcd(x, y) * y : 0n; return v < 0n ? -v : v; }, 1n)),
    'factorial(x, /)': (x) => { let n = wholeArg(x); if (n < 0n) throw err('ValueError', 'factorial() not defined for negative values'); let r = 1n; for (; n > 1n; n--) r *= n; return small(r); },
    'isqrt(n, /)': (n) => {
      const v = wholeArg(n);
      if (v < 0n) throw err('ValueError', 'isqrt() argument must be nonnegative');
      return small(isqrt(v));
    },
    'prod(iterable, /, *, start=1)': (items, start) => { let r = start; for (const x of iter(items)) r = mul(r, x); return r; },
  };
  for (const n of ['sqrt', 'exp', 'log1p', 'expm1', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sinh', 'cosh', 'tanh']) mathTable[n + '(x, /)'] = mathFn(Math[n]);
  for (const n of ['log2', 'log10']) mathTable[n + '(x, /)'] = logOf(Math[n]);
  mathTable['fabs(x, /)'] = (x) => flt(Math.abs(real(x)));
  module('math', mathTable, 'comb perm dist fsum frexp ldexp gamma lgamma erf erfc remainder nextafter ulp cbrt exp2 acosh asinh atanh sumprod');

  // ---- Dates and times ----

  const DAY = 86400000000;
  const NAMES = [['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'],
    ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']];
  const two = (n) => String(n).padStart(2, '0');
  const leap = (y) => y % 4 === 0 && (y % 100 !== 0 || y % 400 === 0);
  const daysIn = (y, m) => [31, leap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1];
  // Microseconds from 1970 of a calendar time (no time zone in it).
  function calendar(y, mo, d, h, mi, s, us) {
    const t = new Date(0);
    t.setUTCFullYear(y, mo - 1, d);
    t.setUTCHours(h, mi, s);
    return t.getTime() * 1000 + us;
  }
  function parts(us) {
    const ms = Math.floor(us / 1000);
    const t = new Date(ms);
    const y = t.getUTCFullYear();
    return { y, m: t.getUTCMonth() + 1, d: t.getUTCDate(), H: t.getUTCHours(), M: t.getUTCMinutes(), S: t.getUTCSeconds(), f: us - Math.floor(us / 1e6) * 1e6,
      w: (t.getUTCDay() + 6) % 7, j: Math.floor((us - calendar(y, 1, 1, 0, 0, 0, 0)) / DAY) + 1 };
  }
  // A moment (milliseconds) as the calendar here shows it.
  const local = (ms) => { const t = new Date(ms); return calendar(t.getFullYear(), t.getMonth() + 1, t.getDate(), t.getHours(), t.getMinutes(), t.getSeconds(), 0) + (Math.floor(ms) - Math.floor(ms / 1000) * 1000) * 1000; };
  const moment = (us) => { const p = parts(us); const t = new Date(0); t.setFullYear(p.y, p.m - 1, p.d); t.setHours(p.H, p.M, p.S); return t.getTime() / 1000; };

  function strftime(f, p, timed) {
    return needText(f, 'strftime() argument 1').replace(/%([\s\S]?)/g, (all, c) => {
      const h = p.H % 12 || 12;
      switch (c) {
        case 'Y': return String(p.y);
        case 'y': return two(p.y % 100);
        case 'm': return two(p.m);
        case 'd': return two(p.d);
        case 'H': return two(p.H);
        case 'I': return two(h);
        case 'M': return two(p.M);
        case 'S': return two(p.S);
        case 'p': return p.H < 12 ? 'AM' : 'PM';
        case 'a': return NAMES[0][p.w].slice(0, 3);
        case 'A': return NAMES[0][p.w];
        case 'b': return NAMES[1][p.m - 1].slice(0, 3);
        case 'B': return NAMES[1][p.m - 1];
        case 'j': return String(p.j).padStart(3, '0');
        case 'w': return String((p.w + 1) % 7);
        case 'U': return two(Math.floor((p.j + 6 - (p.w + 1) % 7) / 7));
        case 'W': return two(Math.floor((p.j + 6 - p.w) / 7));
        case 'c': return NAMES[0][p.w].slice(0, 3) + ' ' + NAMES[1][p.m - 1].slice(0, 3) + ' ' + String(p.d).padStart(2) + ' ' + two(p.H) + ':' + two(p.M) + ':' + two(p.S) + ' ' + p.y;
        case 'x': case 'D': return two(p.m) + '/' + two(p.d) + '/' + two(p.y % 100);
        case 'X': case 'T': return two(p.H) + ':' + two(p.M) + ':' + two(p.S);
        case 'R': return two(p.H) + ':' + two(p.M);
        case 'F': return p.y + '-' + two(p.m) + '-' + two(p.d);
        case 'f': if (timed) return String(p.f).padStart(6, '0'); break;
        case 'z': case 'Z': if (timed) return ''; break;
        case '%': return '%';
      }
      throw refused("strftime() with '" + all + "' is not supported.");
    });
  }
  const PARSE = { d: '(3[0-1]|[1-2]\\d|0[1-9]|[1-9]| [1-9])', m: '(1[0-2]|0[1-9]|[1-9])', Y: '(\\d{4})', y: '(\\d\\d)', H: '(2[0-3]|[0-1]\\d|\\d)', I: '(1[0-2]|0[1-9]|[1-9])',
    M: '([0-5]\\d|\\d)', S: '(6[0-1]|[0-5]\\d|\\d)', f: '(\\d{1,6})', p: '(am|pm)', j: '(36[0-6]|3[0-5]\\d|[1-2]\\d\\d|0[1-9]\\d|00[1-9]|[1-9]\\d|0[1-9]|[1-9])' };
  const byLength = (list) => '(' + Array.from(list).sort((x, y) => y.length - x.length).join('|') + ')';
  PARSE.B = byLength(NAMES[1]);
  PARSE.b = '(' + NAMES[1].map((n) => n.slice(0, 3)).join('|') + ')';
  PARSE.A = byLength(NAMES[0]);
  PARSE.a = '(' + NAMES[0].map((n) => n.slice(0, 3)).join('|') + ')';
  function strptime(s, f) {
    needText(s, 'strptime() argument 1');
    needText(f, 'strptime() argument 2');
    const order_ = [];
    const spelled = f.replace(/%F/g, '%Y-%m-%d').replace(/%T/g, '%H:%M:%S');
    if (spelled !== f) throw err('ValueError', "'" + (f.includes('%F') ? 'F' : 'T') + "' is a bad directive in format '" + f + "'");
    const re = f.replace(/([\\.^$*+?(){}[\]|])/g, '\\$1').replace(/\s+/g, '\\s+').replace(/%([\s\S]?)/g, (all, c) => {
      if (c === '%') return '%';
      if (!PARSE[c]) throw 'zZUWwcxXGuV'.includes(c) && c ? refused("strptime() with '" + all + "' is not supported.") : err('ValueError', c ? "'" + c + "' is a bad directive in format '" + f + "'" : "stray % in format '" + f + "'");
      if (order_.includes(c)) throw refused("strptime() with '" + all + "' twice is not supported.");
      order_.push(c);
      return PARSE[c];
    });
    const m = new RegExp('^' + re, 'i').exec(s);
    if (!m) throw err('ValueError', 'time data ' + reprText(s) + ' does not match format ' + reprText(f));
    if (m[0].length !== s.length) throw err('ValueError', 'unconverted data remains: ' + s.slice(m[0].length));
    const got = {};
    order_.forEach((c, i) => { got[c] = m[i + 1]; });
    const num = (c, d) => (got[c] === undefined ? d : Number(got[c]));
    const month = (n) => NAMES[1].findIndex((x) => x.slice(0, 3).toLowerCase() === n.slice(0, 3).toLowerCase()) + 1;
    let y = num('Y', undefined);
    if (y === undefined) y = got.y === undefined ? 1900 : num('y') + (num('y') < 69 ? 2000 : 1900);
    let mo = got.B ? month(got.B) : got.b ? month(got.b) : num('m', 1);
    let d = num('d', 1);
    if (got.j !== undefined) {
      if (got.d !== undefined || got.m !== undefined || got.b || got.B) throw refused("strptime() with '%j' beside a month or a day is not supported.");
      const p = parts(calendar(y, 1, 1, 0, 0, 0, 0) + (num('j') - 1) * DAY);
      mo = p.m; d = p.d;
    }
    let H = num('H', 0);
    if (got.I !== undefined) { H = num('I') % 12; if (got.p && got.p.toLowerCase() === 'pm') H += 12; }
    if (d > daysIn(y, mo)) throw err('ValueError', 'day is out of range for month');
    return { y, m: mo, d, H, M: num('M', 0), S: num('S', 0), f: got.f === undefined ? 0 : Number(got.f.padEnd(6, '0')) };
  }

  const inDatetime = (t) => { t.module = 'datetime'; return t; };
  const DATE = inDatetime(type('date'));
  const DATETIME = inDatetime(type('datetime', DATE));
  const DELTA = inDatetime(type('timedelta'));
  class PyDelta extends Py {
    constructor(us) {
      super();
      const days = Math.floor(us / DAY);
      if (Math.abs(days) > 999999999) throw err('OverflowError', 'days=' + days + '; must have magnitude <= 999999999');
      if (!Number.isSafeInteger(us)) throw refused('A time span this long is not supported.');
      this.us = us === 0 ? 0 : us;
    }
    get days() { return Math.floor(this.us / DAY); }
    get rest() { return this.us - this.days * DAY; }
    text() {
      const d = this.days, r = this.rest, s = Math.floor(r / 1e6), f = r - s * 1e6;
      return (d ? d + ' day' + (Math.abs(d) === 1 ? '' : 's') + ', ' : '') + Math.floor(s / 3600) + ':' + two(Math.floor(s / 60) % 60) + ':' + two(s % 60) + (f ? '.' + String(f).padStart(6, '0') : '');
    }
    repr() {
      const s = Math.floor(this.rest / 1e6), f = this.rest - s * 1e6;
      const list = [this.days ? 'days=' + this.days : '', s ? 'seconds=' + s : '', f ? 'microseconds=' + f : ''].filter((x) => x);
      return 'datetime.timedelta(' + (list.join(', ') || '0') + ')';
    }
  }
  kindOf(PyDelta, DELTA);
  class PyDate extends Py {
    constructor(t, us) {
      super();
      if (!Number.isSafeInteger(us)) throw err('OverflowError', 'date value out of range');
      Object.defineProperty(this, 't', { value: t });
      this.us = us;
    }
    get p() { return parts(this.us); }
    get timed() { return this.t === DATETIME; }
    moved(us, sign) {
      if (this.timed) return new PyDate(DATETIME, this.us + (sign || 1) * us);
      return new PyDate(DATE, this.us + (sign || 1) * Math.floor(us / DAY) * DAY);
    }
    strftime(f) { return strftime(f, this.p, true); }
    text() { return this.iso(' ', 'auto'); }
    iso(sep, spec) {
      const p = this.p;
      const date = String(p.y).padStart(4, '0') + '-' + two(p.m) + '-' + two(p.d);
      if (!this.timed) return date;
      const long = two(p.H) + ':' + two(p.M) + ':' + two(p.S);
      const us = String(p.f).padStart(6, '0');
      const kinds = { hours: two(p.H), minutes: long.slice(0, 5), seconds: long, milliseconds: long + '.' + us.slice(0, 3), microseconds: long + '.' + us, auto: p.f ? long + '.' + us : long };
      if (!own(kinds, spec)) throw err('ValueError', 'Unknown timespec value');
      return date + sep + kinds[spec];
    }
    repr() {
      const p = this.p;
      if (!this.timed) return 'datetime.date(' + [p.y, p.m, p.d].join(', ') + ')';
      const l = [p.y, p.m, p.d, p.H, p.M, p.S, p.f];
      if (l[6] === 0) { l.pop(); if (l[5] === 0) l.pop(); }
      return 'datetime.datetime(' + l.join(', ') + ')';
    }
  }
  function dateOf(t, y, m, d, H, M, S, f) {
    const n = [y, m, d, H, M, S, f].map((v) => index(v));
    const need = (v, a, z, name) => { if (v < a || v > z) throw err('ValueError', name === 'year' ? 'year ' + v + ' is out of range' : name + ' must be in ' + a + '..' + z); };
    need(n[0], 1, 9999, 'year');
    need(n[1], 1, 12, 'month');
    if (n[2] < 1 || n[2] > daysIn(n[0], n[1])) throw err('ValueError', 'day is out of range for month');
    need(n[3], 0, 23, 'hour');
    need(n[4], 0, 59, 'minute');
    need(n[5], 0, 59, 'second');
    need(n[6], 0, 999999, 'microsecond');
    return new PyDate(t, calendar(...n));
  }
  make(DATE, 'year, month, day', (y, m, d) => dateOf(DATE, y, m, d, 0, 0, 0, 0));
  make(DATETIME, 'year, month, day, hour=0, minute=0, second=0, microsecond=0', (...a) => dateOf(DATETIME, ...a));
  make(DELTA, 'days=0, seconds=0, microseconds=0, milliseconds=0, minutes=0, hours=0, weeks=0', (d, s, us, ms, mi, h, w) => {
    const units = [['microseconds', us, 1], ['milliseconds', ms, 1000], ['seconds', s, 1e6], ['minutes', mi, 6e7], ['hours', h, 3.6e9], ['days', d, DAY], ['weeks', w, 7 * DAY]];
    // Whole parts are added exactly, and what is left of the floats is rounded once, half to even.
    let total = 0n;
    let left = 0;
    for (const [name, v, unit] of units) {
      if (!isNum(v)) throw err('TypeError', 'unsupported type for timedelta ' + name + ' component: ' + typeName(v));
      if (isInt(v)) { total += big(v) * BigInt(unit); continue; }
      const i = Math.trunc(v.v);
      total += big(toInt(flt(i))) * BigInt(unit);
      const more = (v.v - i) * unit;
      total += BigInt(Math.trunc(more));
      left += more - Math.trunc(more);
    }
    const round = (x) => (x < 0 ? -Math.floor(-x + 0.5) : Math.floor(x + 0.5));
    let last = round(left);
    if (Math.abs(last - left) === 0.5) { const odd = total % 2n === 0n ? 0 : 1; last = 2 * round((left + odd) * 0.5) - odd; }
    return new PyDelta(Number(total + BigInt(last)));
  });
  // A number of seconds since 1970, as a time the calendar has.
  function clock(x) {
    if (!isNum(x)) throw err('TypeError', "'" + typeName(x) + "' object cannot be interpreted as an integer");
    const v = dbl(x);
    if (Number.isNaN(v)) throw err('ValueError', 'Invalid value NaN (not a number)');
    if (Math.abs(v) > 9e18) throw err('OverflowError', 'timestamp out of range for platform time_t');
    if (v < -62135596800 || v > 253402300799) throw refused('A time before the year 1 or after 9999 is not supported.');
    return v;
  }
  const today = () => { const us = local(Date.now()); return us - (us - Math.floor(us / DAY) * DAY); };
  const noZone = (tz) => { if (tz !== null) throw refused('Time zones are not supported in ZestSSH Python scripts.'); };
  const stat = (t, table) => { const o = functions({}, table); for (const n of Object.keys(o)) t.d.set(n, new PyStatic(o[n])); };
  methods(DATE, {
    year: (x) => x.p.y, month: (x) => x.p.m, day: (x) => x.p.d,
    'strftime(format)': (x, f) => x.strftime(f),
    'isoformat()': (x) => x.iso('T', 'auto'),
    'weekday()': (x) => x.p.w,
    'isoweekday()': (x) => x.p.w + 1,
    'ctime()': (x) => strftime('%c', x.p, true),
    'timetuple()': (x) => structOf(x.p, -1),
    'replace(year=?, month=?, day=?)': (x, y, m, d) => dateOf(DATE, y === undefined ? x.p.y : y, m === undefined ? x.p.m : m, d === undefined ? x.p.d : d, 0, 0, 0, 0),
  }, 'toordinal fromordinal isocalendar fromisocalendar fromisoformat min max resolution');
  stat(DATE, {
    'today()': () => new PyDate(DATE, today()),
    'fromtimestamp(timestamp, /)': (s) => { const us = local(clock(s) * 1000); return new PyDate(DATE, us - (us - Math.floor(us / DAY) * DAY)); },
  });
  const stamp = (s, zone) => {
    const v = clock(s);
    const us = Number(roundTo(flt((v - Math.floor(v)) * 1e6), null));
    return new PyDate(DATETIME, (zone ? local(Math.floor(v) * 1000) : Math.floor(v) * 1e6) + us);
  };
  methods(DATETIME, {
    hour: (x) => x.p.H, minute: (x) => x.p.M, second: (x) => x.p.S, microsecond: (x) => x.p.f, tzinfo: () => null,
    'date()': (x) => new PyDate(DATE, Math.floor(x.us / DAY) * DAY),
    "isoformat(sep='T', timespec='auto')": (x, sep, spec) => {
      if (typeof sep !== 'string' || len(sep) !== 1) throw err('TypeError', 'isoformat() argument 1 must be a unicode character, not ' + typeName(sep));
      return x.iso(sep, needText(spec, 'isoformat() argument 2'));
    },
    'timestamp()': (x) => flt(moment(x.us) + x.p.f / 1e6),
    'replace(year=?, month=?, day=?, hour=?, minute=?, second=?, microsecond=?)': (x, ...n) => { const p = x.p; const now = [p.y, p.m, p.d, p.H, p.M, p.S, p.f]; return dateOf(DATETIME, ...now.map((v, i) => (n[i] === undefined ? v : n[i]))); },
  }, 'time timetz astimezone utcoffset dst tzname utctimetuple combine fold');
  stat(DATETIME, {
    'now(tz=None)': (tz) => { noZone(tz); return new PyDate(DATETIME, local(Date.now())); },
    'today()': () => new PyDate(DATETIME, local(Date.now())),
    'utcnow()': () => new PyDate(DATETIME, Date.now() * 1000),
    'fromtimestamp(timestamp, tz=None)': (s, tz) => { noZone(tz); return stamp(s, true); },
    'utcfromtimestamp(timestamp, /)': (s) => stamp(s, false),
    'strptime(date_string, format, /)': (s, f) => { const p = strptime(s, f); return dateOf(DATETIME, p.y, p.m, p.d, p.H, p.M, p.S, p.f); },
  });
  methods(DELTA, {
    days: (x) => x.days,
    seconds: (x) => Math.floor(x.rest / 1e6),
    microseconds: (x) => x.rest - Math.floor(x.rest / 1e6) * 1e6,
    'total_seconds()': (x) => truediv(x.us, 1000000),
  }, 'min max resolution');
  module('datetime', { date: DATE, datetime: DATETIME, timedelta: DELTA, MINYEAR: 1, MAXYEAR: 9999 }, 'time timezone tzinfo UTC');

  // A tuple whose items have names too: struct_time, sys.version_info.
  function named(name, fields, values) {
    const t = mkTuple(values);
    t.fields = Object.create(null);
    fields.forEach((f, i) => { t.fields[f] = i; });
    t.shown = name;
    return t;
  }
  const structOf = (p, dst) => named('time.struct_time', ['tm_year', 'tm_mon', 'tm_mday', 'tm_hour', 'tm_min', 'tm_sec', 'tm_wday', 'tm_yday', 'tm_isdst'], [p.y, p.m, p.d, p.H, p.M, p.S, p.w, p.j, dst]);
  function summer(ms) {
    const t = new Date(ms);
    const off = (m) => new Date(t.getFullYear(), m, 1).getTimezoneOffset();
    return t.getTimezoneOffset() < Math.max(off(0), off(6)) ? 1 : 0;
  }
  const localStruct = (s) => { const ms = s === null ? Date.now() : Math.floor(clock(s)) * 1000; return structOf(parts(local(ms)), summer(ms)); };
  function ofStruct(t) {
    if (t === null) return parts(local(Date.now()));
    if (!(t instanceof PyTuple) || t.length !== 9) throw err('TypeError', 'Tuple or struct_time argument required');
    const n = Array.from(t, (v) => index(v));
    if (n[1] < 1 || n[1] > 12 || n[2] < 1 || n[2] > 31 || n[3] < 0 || n[3] > 23 || n[4] < 0 || n[4] > 59 || n[5] < 0 || n[5] > 61) throw err('ValueError', 'a part of the time is out of range');
    return { y: n[0], m: n[1], d: n[2], H: n[3], M: n[4], S: n[5], f: 0, w: n[6], j: n[7] };
  }
  const began = Date.now();
  module('time', {
    'sleep(secs, /)': (s) => {
      if (!isNum(s)) throw err('TypeError', "'" + typeName(s) + "' object cannot be interpreted as an integer");
      const v = dbl(s);
      if (Number.isNaN(v)) throw err('ValueError', 'Invalid value NaN (not a number)');
      if (Math.abs(v) > 9e9) throw err('OverflowError', 'timestamp out of range for platform time_t');
      if (v < 0) throw err('ValueError', 'sleep length must be non-negative');
      if (v > 3600) throw refused('time.sleep() of more than an hour is not supported.');
      __callHost('crt.sleep', { ms: Math.ceil(v * 1000) });
    },
    'time()': () => flt(Date.now() / 1000),
    'time_ns()': () => mul(Date.now(), 1000000),
    'monotonic()': () => flt((Date.now() - began) / 1000),
    'perf_counter()': () => flt((Date.now() - began) / 1000),
    'localtime(secs=None, /)': localStruct,
    'gmtime(secs=None, /)': (s) => structOf(parts((s === null ? Math.floor(Date.now() / 1000) : Math.floor(clock(s))) * 1e6), 0),
    'mktime(t, /)': (t) => { const p = ofStruct(t); return flt(moment(calendar(p.y, p.m, p.d, p.H, p.M, p.S, 0))); },
    'strftime(format, t=None, /)': (f, t) => strftime(f, ofStruct(t), false),
    'ctime(secs=None, /)': (s) => strftime('%c', ofStruct(localStruct(s)), false),
    'asctime(t=None, /)': (t) => strftime('%c', ofStruct(t), false),
    'strptime(string, format, /)': (s, f) => { const p = strptime(s, f); return structOf(parts(calendar(p.y, p.m, p.d, p.H, p.M, p.S, 0)), -1); },
  }, 'timezone altzone tzname daylight process_time thread_time monotonic_ns perf_counter_ns clock tzset get_clock_info struct_time');

  // ---- sys, string, os ----

  const version = named('sys.version_info', ['major', 'minor', 'micro', 'releaselevel', 'serial'], [3, 12, 0, 'final', 0]);
  const argv = ['script.py'];
  if (crt.Arguments) for (let i = 0; i < crt.Arguments.Count; i++) argv.push(String(crt.Arguments.GetArg(i)));
  module('sys', {
    argv,
    version: '3.12 (ZestSSH sandbox)',
    version_info: version,
    platform: 'zestssh',
    maxsize: 9223372036854775807n,
    byteorder: 'little',
    stdout: new PyStd(),
    stderr: new PyStd(),
    'exit(status=None, /)': (code) => { throw say(new PyExc(X.SystemExit, code === null ? [] : [code])); },
    'getrecursionlimit()': () => 1000,
    'setrecursionlimit(limit, /)': () => null,
  }, 'stdin path modules exc_info executable getsizeof getdefaultencoding settrace gettrace stdlib_module_names hexversion implementation float_info int_info prefix');
  const lowers = 'abcdefghijklmnopqrstuvwxyz';
  const marks = '!"#$%&\'()*+,-./:;<=>?@[\\]^_`{|}~';
  module('string', {
    ascii_lowercase: lowers, ascii_uppercase: lowers.toUpperCase(), ascii_letters: lowers + lowers.toUpperCase(),
    digits: '0123456789', hexdigits: '0123456789abcdefABCDEF', octdigits: '01234567', punctuation: marks,
    whitespace: ' \t\n\r\x0b\x0c', printable: '0123456789' + lowers + lowers.toUpperCase() + marks + ' \t\n\r\x0b\x0c',
    'capwords(s, sep=None)': (s, sep) => (sep === null ? splitWords(s, -1) : splitBy(s, sep, -1)).map(capital).join(sep === null ? ' ' : sep),
  }, 'Template Formatter');

  // Paths: with / as everywhere, and with \ or a drive as Windows reads them (elsewhere they mean nothing).
  const path_ = (p) => { if (typeof p !== 'string') throw err('TypeError', 'expected str, bytes or os.PathLike object, not ' + typeName(p)); return p; };
  const isWin = (p) => p.includes('\\') || /^[A-Za-z]:/.test(p);
  function splitPath(p) {
    path_(p);
    const m = isWin(p) ? /^((?:[A-Za-z]:)?[\s\S]*?)([^\\/]*)$/.exec(p) : /^([\s\S]*?)([^/]*)$/.exec(p);
    const drive = isWin(p) && /^[A-Za-z]:/.test(p) ? p.slice(0, 2) : '';
    if (drive && m[2].startsWith(drive)) return [drive, m[2].slice(2)];
    const root = m[1].slice(drive.length);
    const kept = root.replace(isWin(p) ? /[\\/]+$/ : /\/+$/, '');
    return [drive + (kept || root), m[2]];
  }
  const osPath = module('os.path', {
    sep: '/',
    'join(path, *paths)': (first, rest) => {
      const all = [first, ...rest].map(path_);
      const win = all.some(isWin);
      if (win && all.slice(1).some((p) => /^[A-Za-z]:|^[\\/]/.test(p))) throw refused('os.path.join() with a second path from a root or a drive is not supported.');
      let out = all[0];
      for (const p of all.slice(1)) {
        if (!win && p.startsWith('/')) out = p;
        else if (out === '' || (win ? /[\\/:]$/ : /\/$/).test(out)) out += p;
        else out += (win ? '\\' : '/') + p;
      }
      return out;
    },
    'split(p, /)': (p) => mkTuple(splitPath(p)),
    'basename(p, /)': (p) => splitPath(p)[1],
    'dirname(p, /)': (p) => splitPath(p)[0],
    'splitext(p, /)': (p) => {
      const name = splitPath(p)[1];
      const dots = /^\.*/.exec(name)[0].length;
      const i = name.lastIndexOf('.');
      return mkTuple(i < dots ? [p, ''] : [p.slice(0, p.length - name.length + i), name.slice(i)]);
    },
    'exists(path, /)': (p) => files('fso.fileExists', { path: path_(p) }, p) === true || files('fso.folderExists', { path: p }, p) === true,
    'isfile(path, /)': (p) => files('fso.fileExists', { path: path_(p) }, p) === true,
    'isdir(path, /)': (p) => files('fso.folderExists', { path: path_(p) }, p) === true,
    'isabs(path, /)': (p) => (isWin(path_(p)) ? /^(?:[A-Za-z]:)?[\\/]/.test(p) : p.startsWith('/')),
  }, 'abspath normpath realpath relpath expanduser expandvars getsize getmtime getctime getatime commonprefix commonpath islink samefile normcase splitdrive lexists curdir pardir');
  const folder = (p) => files('fso.folderExists', { path: path_(p) }, p) === true;
  const exists = (p) => say(new PyExc(X.FileExistsError, [17, 'File exists', p]));
  const gone = (p) => { files('fso.deleteFile', { path: path_(p) }, p); };
  module('os', {
    path: osPath, sep: '/', linesep: '\n', name: 'posix',
    error: X.OSError,
    "listdir(path='.')": (p) => Array.from(files('fso.listDirectory', { path: path_(p) }, p)),
    'makedirs(name, mode=511, exist_ok=False)': (p, mode, ok) => { if (folder(p)) { if (!bool(ok)) throw exists(p); return; } files('fso.createFolder', { path: p }, p); },
    'mkdir(path, mode=511)': (p) => {
      if (folder(p)) throw exists(p);
      const up = splitPath(p)[0];
      if (up && !folder(up)) throw say(new PyExc(X.FileNotFoundError, [2, 'No such file or directory', p]));
      files('fso.createFolder', { path: p }, p);
    },
    'remove(path)': gone,
    'unlink(path)': gone,
  }, 'environ getenv getcwd chdir system popen exec startfile walk rename replace rmdir stat getpid kill scandir removedirs access chmod urandom');

  // ---- json ----

  function jsonParse(s) {
    if (typeof s !== 'string') throw err('TypeError', 'the JSON object must be str, bytes or bytearray, not ' + typeName(s));
    if (s.startsWith('\ufeff')) throw jsonError('Unexpected UTF-8 BOM (decode using utf-8-sig)', 0);
    let i = 0;
    function jsonError(message, at) {
      const line = s.slice(0, at).split('\n');
      const where = 'line ' + line.length + ' column ' + (len(line[line.length - 1]) + 1) + ' (char ' + place(s, at) + ')';
      const e = say(new PyExc(X.JSONDecodeError, [message + ': ' + where]));
      e.d.set('msg', message); e.d.set('doc', s); e.d.set('pos', place(s, at)); e.d.set('lineno', line.length); e.d.set('colno', len(line[line.length - 1]) + 1);
      return e;
    }
    const blank = () => { while (i < s.length && ' \t\n\r'.includes(s[i])) i++; };
    const NUM = /-?(?:0|[1-9]\d*)(\.\d+)?([eE][-+]?\d+)?/y;
    function string() {
      const start = i++;
      let out = '';
      for (;;) {
        const m = /[^"\\\x00-\x1f]*/y;
        m.lastIndex = i;
        out += m.exec(s)[0];
        i = m.lastIndex;
        const c = s[i];
        if (c === undefined) throw jsonError('Unterminated string starting at', start);
        if (c === '"') { i++; return out; }
        if (c !== '\\') throw jsonError('Invalid control character at', i);
        const e = s[i + 1];
        if (e === undefined) throw jsonError('Unterminated string starting at', start);
        if (e === 'u') {
          const h = s.slice(i + 2, i + 6);
          if (!/^[0-9a-fA-F]{4}$/.test(h)) throw jsonError('Invalid \\uXXXX escape', i + 1);
          out += String.fromCharCode(Number.parseInt(h, 16));
          i += 6;
          continue;
        }
        const v = { '"': '"', '\\': '\\', '/': '/', b: '\b', f: '\f', n: '\n', r: '\r', t: '\t' }[e];
        if (v === undefined) throw jsonError('Invalid \\escape', i);
        out += v;
        i += 2;
      }
    }
    function value() {
      const c = s[i];
      if (c === '"') return string();
      if (c === '{') {
        const d = new PyDict();
        i++;
        blank();
        if (s[i] === '}') { i++; return d; }
        for (;;) {
          if (s[i] !== '"') throw jsonError('Expecting property name enclosed in double quotes', i);
          const k = string();
          blank();
          if (s[i] !== ':') throw jsonError("Expecting ':' delimiter", i);
          i++;
          blank();
          d.set(k, value());
          blank();
          if (s[i] === '}') { i++; return d; }
          if (s[i] !== ',') throw jsonError("Expecting ',' delimiter", i);
          i++;
          blank();
        }
      }
      if (c === '[') {
        const l = [];
        i++;
        blank();
        if (s[i] === ']') { i++; return l; }
        for (;;) {
          l.push(value());
          blank();
          if (s[i] === ']') { i++; return l; }
          if (s[i] !== ',') throw jsonError("Expecting ',' delimiter", i);
          i++;
          blank();
        }
      }
      for (const [w, v] of [['null', null], ['true', true], ['false', false], ['NaN', flt(NaN)], ['Infinity', flt(Infinity)], ['-Infinity', flt(-Infinity)]]) {
        if (s.startsWith(w, i)) { i += w.length; return v; }
      }
      NUM.lastIndex = i;
      const m = NUM.exec(s);
      if (!m) throw jsonError('Expecting value', i);
      i = NUM.lastIndex;
      return m[1] || m[2] ? flt(Number(m[0])) : small(BigInt(m[0]));
    }
    blank();
    const v = value();
    blank();
    if (i < s.length) throw jsonError('Extra data', i);
    return v;
  }
  function jsonText(s, ascii) {
    let t = '"';
    for (const c of s.split('')) {
      const u = c.charCodeAt(0);
      if (c === '"' || c === '\\') t += '\\' + c;
      else if (c === '\n') t += '\\n';
      else if (c === '\r') t += '\\r';
      else if (c === '\t') t += '\\t';
      else if (c === '\b') t += '\\b';
      else if (c === '\f') t += '\\f';
      else if (u < 32 || ascii && u > 126) t += '\\u' + u.toString(16).padStart(4, '0');
      else t += c;
    }
    return t + '"';
  }
  function jsonDump(x, ascii, indent, separators, dflt, sort) {
    const step = indent === null ? null : typeof indent === 'string' ? indent : ' '.repeat(Math.max(0, index(indent)));
    let comma = step === null ? ', ' : ',', colon = ': ';
    if (separators !== null) {
      [comma, colon] = unpack(separators, 2, -1);
      needText(comma, 'the item separator');
      needText(colon, 'the key separator');
    }
    const num = (v) => (Number.isFinite(v) ? floatText(v) : Number.isNaN(v) ? 'NaN' : v > 0 ? 'Infinity' : '-Infinity');
    const above = new Set();
    function box(items, open, close, level) {
      if (!items.length) return open + close;
      if (step === null) return open + items.join(comma) + close;
      const nl = '\n' + step.repeat(level + 1);
      return open + nl + items.join(comma + nl) + '\n' + step.repeat(level) + close;
    }
    function key(k) {
      if (typeof k === 'string') return k;
      if (k === null || typeof k === 'boolean') return String(k);
      if (isInt(k)) return String(k);
      if (k instanceof PyFloat) return num(k.v);
      throw err('TypeError', 'keys must be str, int, float, bool or None, not ' + typeName(k));
    }
    function put(v, level) {
      if (v === null || typeof v === 'boolean' || typeof v === 'number' || typeof v === 'bigint') return String(v);
      if (typeof v === 'string') return jsonText(v, ascii);
      if (v instanceof PyFloat) return num(v.v);
      if (above.has(v)) throw err('ValueError', 'Circular reference detected');
      above.add(v);
      try {
        if (isArr(v)) return box(Array.from(v, (y) => put(y, level + 1)), '[', ']', level);
        if (v instanceof PyDict) {
          let pairs = Array.from(v.map.values());
          if (sort) pairs = sorted(pairs, bf('key', 'p', (p) => p[0]), false);
          return box(pairs.map(([k, y]) => jsonText(key(k), ascii) + colon + put(y, level + 1)), '{', '}', level);
        }
        if (dflt === null) throw err('TypeError', 'Object of type ' + typeName(v) + ' is not JSON serializable');
        return put(call(dflt, [v]), level);
      } finally {
        above.delete(v);
      }
    }
    return put(x, 0);
  }
  const DUMP = '*, ensure_ascii=True, indent=None, separators=None, default=None, sort_keys=False';
  module('json', {
    JSONDecodeError: X.JSONDecodeError,
    'loads(s)': jsonParse,
    'load(fp)': (f) => jsonParse(callMethod(f, 'read', [])),
    ['dumps(obj, ' + DUMP + ')']: (x, a, i, s, d, k) => jsonDump(x, bool(a), i, s, d, bool(k)),
    ['dump(obj, fp, ' + DUMP + ')']: (x, f, a, i, s, d, k) => { callMethod(f, 'write', [jsonDump(x, bool(a), i, s, d, bool(k))]); },
  }, 'JSONEncoder JSONDecoder decoder encoder tool');
  X.JSONDecodeError.module = 'json.decoder';

  // ---- csv ----

  const CSVERR = exception('Error', X.Exception);
  CSVERR.module = '_csv';
  const CSVOPTIONS = "dialect='excel', *, delimiter=?, quotechar='\"', quoting=0, lineterminator='\r\n', skipinitialspace=False";
  function csvOptions(dialect, delimiter, quote, quoting, end, skip) {
    if (dialect !== 'excel' && dialect !== 'excel-tab') throw refused('csv with this dialect is not supported; excel and excel-tab are.');
    if (quoting !== 0 && quoting !== 1) throw refused('csv with this quoting is not supported; QUOTE_MINIMAL and QUOTE_ALL are.');
    const sep = delimiter === undefined ? (dialect === 'excel' ? ',' : '\t') : delimiter;
    if (typeof sep !== 'string' || len(sep) !== 1) throw err('TypeError', '"delimiter" must be a 1-character string');
    if (typeof quote !== 'string' || len(quote) !== 1) throw err('TypeError', '"quotechar" must be a 1-character string');
    return { sep, quote, all: quoting === 1, end: needText(end, '"lineterminator"'), skip: bool(skip) };
  }
  function csvRows(source, o) {
    const it = walker(source);
    const row = { line: 0 };
    row.next = () => {
      let fields = [];
      let field = '';
      let state = 'record';
      const save = () => { fields.push(field); field = ''; };
      do {
        const line = nextOf(it);
        if (line === undefined) {
          if (state === 'record') return undefined;
          save();
          return fields;
        }
        if (typeof line !== 'string') throw err('Error', 'iterator should return strings, not ' + typeName(line) + ' (the file should be opened in text mode)');
        row.line++;
        for (const c of [...line, null]) {
          const nl = c === '\n' || c === '\r';
          if (state === 'record') {
            if (c === null) return fields;
            if (nl) { state = 'eat'; continue; }
            state = 'field';
          }
          switch (state) {
            case 'field':
              if (nl || c === null) { save(); state = c === null ? 'done' : 'eat'; }
              else if (c === o.quote) state = 'quoted';
              else if (c === ' ' && o.skip) break;
              else if (c === o.sep) save();
              else { field += c; state = 'plain'; }
              break;
            case 'plain':
              if (nl || c === null) { save(); state = c === null ? 'done' : 'eat'; }
              else if (c === o.sep) { save(); state = 'field'; }
              else field += c;
              break;
            case 'quoted':
              if (c === null) break;
              if (c === o.quote) state = 'quote';
              else field += c;
              break;
            case 'quote':
              if (c === o.quote) { field += c; state = 'quoted'; }
              else if (c === o.sep) { save(); state = 'field'; }
              else if (nl || c === null) { save(); state = c === null ? 'done' : 'eat'; }
              else { field += c; state = 'plain'; }
              break;
            case 'eat':
              if (c === null) state = 'done';
              else if (!nl) throw err('Error', 'new-line character seen in unquoted field - do you need to open the file with newline=\'\'?');
          }
        }
      } while (state !== 'done');
      return fields;
    };
    return row;
  }
  function csvLine(items, o) {
    const cells = Array.from(iter(items), (v) => (v === null ? '' : str(v)));
    const special_ = (t) => t.includes(o.sep) || t.includes(o.quote) || /[\r\n]/.test(t) || Array.from(o.end).some((c) => t.includes(c));
    const out = cells.map((t) => (o.all || special_(t) || cells.length === 1 && t === '' ? o.quote + t.split(o.quote).join(o.quote + o.quote) + o.quote : t));
    return out.join(o.sep) + o.end;
  }
  class PyCsv extends Py { constructor(t) { super(); this.t = t; } }
  const plainClass = (name, table, lacks) => { const t = new PyClass(name, T.object); t.module = '_csv'; methods(t, table, lacks); return t; };
  const WRITER = plainClass('writer', {
    'writerow(row, /)': (w, row) => callMethod(w.to, 'write', [csvLine(row, w.o)]),
    'writerows(rows, /)': (w, rows) => { for (const r of iter(rows)) callMethod(w.to, 'write', [csvLine(r, w.o)]); },
  }, 'dialect');
  const csvReader = (t, rows, next) => { const it = new PyIter(t.name, made(t.name, next).it); it.rows = rows; Object.defineProperty(it, 't', { value: t }); return it; };
  const READER = plainClass('reader', { line_num: (r) => r.rows.line }, 'dialect');
  const DICTREADER = plainClass('DictReader', { fieldnames: (r) => r.names(), line_num: (r) => r.rows.line }, 'restkey restval reader dialect');
  const DICTWRITER = plainClass('DictWriter', {
    fieldnames: (w) => w.names,
    'writeheader()': (w) => callMethod(w.to, 'write', [csvLine(w.names, w.o)]),
    'writerow(rowdict)': (w, row) => callMethod(w.to, 'write', [csvLine(w.row(row), w.o)]),
    'writerows(rowdicts)': (w, rows) => { for (const r of iter(rows)) callMethod(w.to, 'write', [csvLine(w.row(r), w.o)]); },
  }, 'restval extrasaction writer');
  // (Written by hand: the options' own defaults hold a line end, which the short form cannot.)
  const csvSig = (head) => { const s = parseSig(head + "dialect='excel', *, delimiter=?, quotechar='\"', quoting=0, lineterminator=?, skipinitialspace=False"); s.kd[s.k.indexOf('lineterminator')] = '\r\n'; return s; };
  const csvMake = (name, head, impl) => bf(name, csvSig(head), impl);
  READER.make = csvMake('reader', 'csvfile, ', (f, ...o) => { const rows = csvRows(f, csvOptions(...o)); return csvReader(READER, rows, rows.next); });
  WRITER.make = csvMake('writer', 'csvfile, ', (f, ...o) => { const w = new PyCsv(WRITER); w.to = f; w.o = csvOptions(...o); return w; });
  DICTREADER.make = csvMake('DictReader', 'f, fieldnames=None, restkey=None, restval=None, ', (f, names, restkey, restval, ...o) => {
    const rows = csvRows(f, csvOptions(...o));
    let fields = names === null ? null : listOf(names);
    const head = () => { if (fields === null) { const r = rows.next(); if (r !== undefined) fields = r; } return fields; };
    const reader = csvReader(DICTREADER, rows, () => {
      if (head() === null) return undefined;
      let row;
      do { row = rows.next(); if (row === undefined) return undefined; } while (row.length === 0);
      const d = new PyDict(fields.slice(0, row.length).map((k, i) => [k, row[i]]));
      if (row.length > fields.length) d.set(restkey, row.slice(fields.length));
      for (const k of fields.slice(row.length)) d.set(k, restval);
      return d;
    });
    reader.names = head;
    return reader;
  });
  DICTWRITER.make = csvMake('DictWriter', "f, fieldnames, restval='', extrasaction='raise', ", (f, names, restval, extra, ...o) => {
    if (extra !== 'raise' && extra !== 'ignore') throw err('ValueError', "extrasaction (" + str(extra) + ") must be 'raise' or 'ignore'");
    const w = new PyCsv(DICTWRITER);
    w.to = f; w.names = listOf(names); w.o = csvOptions(...o);
    w.row = (row) => {
      if (!(row instanceof PyDict)) throw err('AttributeError', "'" + typeName(row) + "' object has no attribute 'keys'");
      if (extra === 'raise') {
        const wrong = Array.from(row.map.values(), (e) => e[0]).filter((k) => !isIn(k, w.names));
        if (wrong.length) throw err('ValueError', 'dict contains fields not in fieldnames: ' + wrong.map(repr).join(', '));
      }
      return w.names.map((k) => { const v = row.find(k); return v === undefined ? restval : v; });
    };
    return w;
  });
  module('csv', { reader: READER, writer: WRITER, DictReader: DICTREADER, DictWriter: DICTWRITER, Error: CSVERR, QUOTE_MINIMAL: 0, QUOTE_ALL: 1, QUOTE_NONNUMERIC: 2, QUOTE_NONE: 3 },
    'register_dialect unregister_dialect get_dialect list_dialects field_size_limit Dialect excel excel_tab unix_dialect Sniffer QUOTE_STRINGS QUOTE_NOTNULL');

  // ---- re: a pattern read as Python reads it, and written as the JavaScript one that matches the same ----

  const REERR = exception('error', X.Exception);
  REERR.module = 're';
  const FLAG = { I: 2, L: 4, M: 8, S: 16, U: 32, X: 64, A: 256 };
  const FLAGNAME = { 2: 're.IGNORECASE', 8: 're.MULTILINE', 16: 're.DOTALL', 64: 're.VERBOSE', 256: 're.ASCII' };
  const META = /[\^$\\.*+?()[\]{}|\/]/;
  const lit = (c) => (META.test(c) ? '\\' + c : c);
  const inSet = (c) => (META.test(c) || c === '-' ? '\\' + c : c);
  const REF = '\x01';

  function translate(pattern, given) {
    const p = Array.from(pattern);
    let i = 0;
    let groups = 0;
    const names = new Map();
    const open = new Set();
    let f = given;
    const bad = (message, at) => { const e = err('error', message + ' at position ' + (at === undefined ? i : at)); return e; };
    const no = (what) => refused('The regular expression ' + reprText(pattern) + ' uses ' + what + ', which is not supported in ZestSSH Python scripts.');
    // (Inline flags: at the start only, as Python has it.)
    for (let m; (m = /^\(\?([aiLmsux]+)\)/.exec(p.slice(i).join('')));) {
      for (const c of m[1]) f |= FLAG[c.toUpperCase()];
      i += m[0].length;
    }
    if (f & FLAG.L) throw no('LOCALE');
    if (f & FLAG.A && f & FLAG.I) throw no('ASCII with IGNORECASE');
    const ascii = !!(f & FLAG.A);
    const D = ascii ? '0-9' : '\\p{Nd}';
    const W = ascii ? 'a-zA-Z0-9_' : '\\p{L}\\p{N}_';
    const S = ascii ? ' \\t-\\r' : WS;
    const word = '[' + W + ']';
    const node = (src, min, max, extra) => ({ src, min, max, caps: [], maybe: [], ...extra });
    const digit = (c) => c !== undefined && c >= '0' && c <= '9';

    function hex(n) {
      const h = p.slice(i, i + n).join('');
      if (h.length !== n || !/^[0-9a-fA-F]+$/.test(h)) throw bad('incomplete escape');
      i += n;
      const v = Number.parseInt(h, 16);
      if (v > 0x10ffff) throw bad('bad escape');
      return String.fromCodePoint(v);
    }
    // The character an escape says (past its \), or null where it is no single character.
    function escapedChar(c, set) {
      const v = { a: '\x07', f: '\f', n: '\n', r: '\r', t: '\t', v: '\v', '\\': '\\' }[c];
      if (v !== undefined) { i++; return v; }
      if (c === 'x' || c === 'u' || c === 'U') { i++; return hex(c === 'x' ? 2 : c === 'u' ? 4 : 8); }
      if (c === 'N') throw no('\\N{...}');
      if (set && c === 'b') { i++; return '\b'; }
      if (digit(c)) {
        const three = p.slice(i, i + 3).join('');
        const octal = set || c === '0' ? /^[0-7]{1,3}/.exec(three) : /^[0-3][0-7]{2}/.exec(three) || (/^[4-7][0-7]{2}/.test(three) ? bad('octal escape value outside of range 0-0o377') : null);
        if (octal instanceof Error) throw octal;
        if (!octal) { if (set) throw bad('bad escape \\' + c); return null; }
        const n = Number.parseInt(octal[0], 8);
        if (n > 255) throw bad('octal escape value outside of range 0-0o377');
        i += octal[0].length;
        return String.fromCharCode(n);
      }
      if (/[A-Za-z]/.test(c)) return null;
      i++;
      return c;
    }
    function set() {
      const start = i;
      i++;
      const not = p[i] === '^';
      if (not) i++;
      let items = '';
      const others = [];
      let first = true;
      const item = () => {
        if (i >= p.length) throw bad('unterminated character set', start);
        if (p[i] !== '\\') return p[i++];
        i++;
        const c = p[i];
        if (c === undefined) throw bad('bad escape (end of pattern)');
        const kind = { d: D, w: W, s: S, D: ascii ? null : '\\P{Nd}', W: null, S: null };
        if (own(kind, c)) {
          i++;
          return { kind: kind[c], not: kind[c] === null ? '[^' + { D, W, S }[c] + ']' : null };
        }
        const v = escapedChar(c, true);
        if (v === null) throw bad('bad escape \\' + c);
        return v;
      };
      while (first || p[i] !== ']') {
        first = false;
        const at = i;
        const a = item();
        if (p[i] === '-' && i + 1 < p.length && p[i + 1] !== ']') {
          i++;
          const b_ = item();
          if (typeof a !== 'string' || typeof b_ !== 'string' || a.codePointAt(0) > b_.codePointAt(0)) throw bad('bad character range ' + p.slice(at, i).join(''), at);
          items += inSet(a) + '-' + inSet(b_);
        } else if (typeof a === 'string') items += inSet(a);
        else if (a.not) others.push(a.not);
        else items += a.kind;
        if (i >= p.length) throw bad('unterminated character set', start);
      }
      i++;
      if (!others.length) return node((not ? '[^' : '[') + items + ']', 1, 1);
      const any = [...(items ? ['[' + items + ']'] : []), ...others].join('|');
      return node(not ? '(?:(?!' + any + ')[\\s\\S])' : '(?:' + any + ')', 1, 1);
    }
    function reference(n, sure) {
      if (n > groups || open.has(n)) throw n > groups ? bad('invalid group reference ' + n) : bad('cannot refer to an open group');
      if (!sure.has(n)) throw no('a reference to a group that may not have matched');
      return node('(?:\\' + REF + n + REF + ')', 0, Infinity);
    }
    function atom(sure, st) {
      const c = p[i];
      if (c === '.') { i++; return node(st & FLAG.S ? '[\\s\\S]' : '[^\\n]', 1, 1); }
      if (c === '^') { i++; return node(st & FLAG.M ? '(?<![^\\n])' : '^', 0, 0, { place: true }); }
      if (c === '$') { i++; return node(st & FLAG.M ? '(?=\\n|$)' : '(?=\\n?$)', 0, 0, { place: true }); }
      if (c === '[') return set();
      if (c === '(') return groupOf(sure, st);
      if (c !== '\\') { i++; return node(lit(c), 1, 1); }
      i++;
      const e = p[i];
      if (e === undefined) throw bad('bad escape (end of pattern)', i - 1);
      const places = { A: '^', Z: '$', b: '(?:(?<=' + word + ')(?!' + word + ')|(?<!' + word + ')(?=' + word + '))', B: '(?:(?<=' + word + ')(?=' + word + ')|(?<!' + word + ')(?!' + word + ')(?!^$))' };
      if (own(places, e)) { i++; return node(places[e], 0, 0, { place: true }); }
      const kinds = { d: '[' + D + ']', D: '[^' + D + ']', w: word, W: '[^' + W + ']', s: '[' + S + ']', S: '[^' + S + ']' };
      if (own(kinds, e)) { i++; return node(kinds[e], 1, 1); }
      const v = escapedChar(e, false);
      if (v !== null) return node(lit(v), 1, 1);
      if (!digit(e)) throw bad('bad escape \\' + e, i - 1);
      let n = p[i++];
      if (digit(p[i])) n += p[i++];
      return reference(Number(n), sure);
    }
    function groupOf(sure, st) {
      const start = i;
      i++;
      let name = null;
      if (p[i] === '?') {
        i++;
        const c = p[i++];
        const rest = p.slice(i).join('');
        if (c === ':') return inner(sure, st, start, '(?:');
        if (c === '#') {
          while (i < p.length && p[i] !== ')') i++;
          if (p[i++] !== ')') throw bad('missing ), unterminated comment', start);
          return null;
        }
        if (c === '=' || c === '!') {
          const n = inner(sure, st, start, '(?' + c);
          return node(n.src, 0, 0, { place: true, caps: c === '=' ? n.caps : [], maybe: c === '=' ? n.maybe : [] });
        }
        if (c === '<') {
          const k = p[i++];
          if (k !== '=' && k !== '!') throw bad('unknown extension ?<' + (k === undefined ? '' : k), start + 1);
          const before = groups;
          const n = inner(sure, st, start, '(?<' + k);
          if (groups !== before) throw no('a group in a look-behind');
          if (n.min !== n.max) throw err('error', 'look-behind requires fixed-width pattern');
          return node(n.src, 0, 0, { place: true });
        }
        if (c === 'P') {
          const k = p[i++];
          if (k === '=') {
            const m = /^([^)]*)\)/.exec(rest.slice(1));
            if (!m) throw bad('missing ), unterminated name');
            i += Array.from(m[0]).length;
            if (!names.has(m[1])) throw bad('unknown group name ' + reprText(m[1]), start + 4);
            return reference(names.get(m[1]), sure);
          }
          if (k !== '<') throw bad('unknown extension ?P' + (k === undefined ? '' : k), start + 1);
          const m = /^([^>]*)>/.exec(rest.slice(1));
          if (!m) throw bad('missing >, unterminated name', start + 4);
          name = m[1];
          i += Array.from(m[0]).length;
          if (!/^[\p{L}_][\p{L}\p{N}_]*$/u.test(name)) throw bad(name ? 'bad character in group name ' + reprText(name) : 'missing group name', start + 4);
          if (names.has(name)) throw bad('redefinition of group name ' + reprText(name) + ' as group ' + (groups + 1) + '; was group ' + names.get(name), start + 4);
        } else {
          const m = /^([aiLmsux]*)(?:-([imsx]+))?([:)])/.exec(c + rest);
          if (m) {
            if (m[3] === ')') throw bad('global flags not at the start of the expression', start);
            let now = st;
            for (const x of m[1]) now |= FLAG[x.toUpperCase()];
            for (const x of m[2] || '') now &= ~FLAG[x.toUpperCase()];
            if ((now ^ st) & (FLAG.I | FLAG.A | FLAG.L)) throw no('a flag for only a part of it');
            i += m[0].length - 1;
            return inner(sure, now, start, '(?:');
          }
          if (c === '(') throw no('a conditional group');
          if (c === '>') throw no('an atomic group');
          throw bad('unknown extension ?' + (c === undefined ? '' : c), start + 1);
        }
      }
      const n = ++groups;
      if (name !== null) names.set(name, n);
      open.add(n);
      const g = inner(sure, st, start, '(');
      open.delete(n);
      return { ...g, caps: [n, ...g.caps] };
    }
    function inner(sure, st, start, head) {
      const n = either(sure, st);
      if (p[i] !== ')') throw bad('missing ), unterminated subpattern', start);
      i++;
      return { ...n, src: head + n.src + ')', place: false };
    }
    function either(sure, st) {
      const all = [sequence(sure, st)];
      while (p[i] === '|') { i++; all.push(sequence(sure, st)); }
      if (all.length === 1) return all[0];
      return node(all.map((n) => n.src).join('|'), Math.min(...all.map((n) => n.min)), Math.max(...all.map((n) => n.max)), { maybe: all.flatMap((n) => [...n.caps, ...n.maybe]) });
    }
    function sequence(above, st) {
      const sure = new Set(above);
      const out = node('', 0, 0);
      const verbose = st & FLAG.X;
      const skip = () => {
        while (verbose && i < p.length) {
          if (' \t\n\r\v\f'.includes(p[i])) i++;
          else if (p[i] === '#') { while (i < p.length && p[i] !== '\n') i++; }
          else break;
        }
      };
      let last = null;
      const add_ = (n) => {
        out.src += n.src;
        out.min += n.min;
        out.max += n.max;
        out.caps.push(...n.caps);
        out.maybe.push(...n.maybe);
        for (const c of n.caps) sure.add(c);
      };
      const numberAt = (k) => { let t = ''; while (digit(p[k])) t += p[k++]; return [t, k]; };
      for (;;) {
        skip();
        const c = p[i];
        if (c === undefined || c === '|' || c === ')') break;
        let min = null, max = Infinity;
        const at = i;
        if (c === '*') { min = 0; i++; }
        else if (c === '+') { min = 1; i++; }
        else if (c === '?') { min = 0; max = 1; i++; }
        else if (c === '{') {
          const [lo, k] = numberAt(i + 1);
          let hi = lo, j = k;
          if (p[j] === ',') [hi, j] = numberAt(j + 1);
          if (p[j] === '}' && j > i + 1) {
            min = lo ? Number(lo) : 0;
            max = hi ? Number(hi) : k === j ? min : Infinity;
            if (max < min) throw bad('min repeat greater than max repeat', at);
            i = j + 1;
          }
        }
        if (min === null) {
          if (last) add_(last);
          last = c === '{' ? (i++, node('\\{', 1, 1)) : atom(sure, st);
          if (last) last.again = false;
          else last = node('', 0, 0, { comment: true });
          // (Its groups are known to what follows at once: a repeat of it takes that back.)
          for (const n of last.caps) sure.add(n);
          continue;
        }
        if (!last || last.place && !last.src.startsWith('(?=') && !last.src.startsWith('(?!') || last.comment) throw bad('nothing to repeat', at);
        if (last.again) throw bad('multiple repeat', at);
        if (last.place) throw no('a repeated look-around');
        let how = '';
        if (p[i] === '?') { how = '?'; i++; }
        else if (p[i] === '+') throw no('a possessive repeat');
        if (last.min === 0 && !(min === max)) throw no('a repeat of something that can match nothing');
        if (max > 1 && last.maybe.length) throw no('a group that not every repeat of it matches');
        const single = /^(?:\\?[\s\S]|\[(?:[^\]\\]|\\[\s\S])*\]|\((?:[^()\\]|\\[\s\S])*\))$/u.test(last.src);
        const src = (single ? last.src : '(?:' + last.src + ')') + (min === 0 && max === Infinity ? '*' : min === 1 && max === Infinity ? '+' : min === 0 && max === 1 ? '?' : '{' + min + (max === min ? '' : ',' + (max === Infinity ? '' : max)) + '}') + how;
        const times_ = (n, k) => (n === 0 || k === 0 ? 0 : n * k);
        const next = node(src, times_(last.min, min), times_(last.max, max), min === 0 ? { maybe: [...last.caps, ...last.maybe] } : { caps: last.caps, maybe: last.maybe });
        if (min === 0) for (const n of last.caps) if (!above.has(n)) sure.delete(n);
        next.again = true;
        last = next;
      }
      if (last) add_(last);
      return out;
    }
    const top = either(new Set(), f);
    if (i < p.length) throw bad('unbalanced parenthesis');
    return { src: top.src, groups, names, flags: f, i: !!(f & FLAG.I) };
  }

  class PyPattern extends Py {
    constructor(pattern, flags) {
      super();
      this.pattern = pattern;
      this.given = flags;
      const t = translate(pattern, flags);
      this.groups = t.groups;
      this.names = t.names;
      this.flags = t.flags;
      this.tr = t;
      this.made = {};
    }
    re(kind) {
      if (this.made[kind]) return this.made[kind];
      const u = this.tr.i ? 'ui' : 'u';
      const from = kind === 'rest' ? 1 : 0;
      const src = this.tr.src.replace(/\x01(\d+)\x01/g, (_, n) => String(Number(n) + from));
      const whole = { search: src, match: src, full: '(?:' + src + ')$', rest: '(?=([\\s\\S]*))(?:' + src + ')(?!\\1$)' }[kind.replace('+d', '')];
      return (this.made[kind] = new RegExp(whole, u + (kind === 'search' ? 'g' : 'y') + (kind.endsWith('+d') ? 'd' : '')));
    }
    at(kind, s, i) {
      const re = this.re(kind);
      re.lastIndex = i;
      const m = re.exec(s);
      return m ? new PyMatch(this, s, m.index, kind === 'rest' ? [m[0], ...m.slice(2)] : Array.from(m), kind) : null;
    }
    // Every match, one after the other, as Python goes on after one that is empty.
    *all(s) {
      let i = 0;
      let empty = false;
      while (i <= s.length) {
        let m = null;
        if (empty) {
          m = this.at('rest', s, i);
          if (!m) { if (i >= s.length) return; i += s.codePointAt(i) > 0xffff ? 2 : 1; }
        }
        if (!m) m = this.at('search', s, i);
        if (!m) return;
        yield m;
        i = m.i + m.caps[0].length;
        empty = m.caps[0].length === 0;
      }
    }
    repr() {
      const on = Object.keys(FLAGNAME).filter((n) => this.given & n).map((n) => FLAGNAME[n]);
      return 're.compile(' + reprText(this.pattern) + (on.length ? ', ' + on.join('|') : '') + ')';
    }
  }
  const PATTERN = new PyClass('Pattern', T.object);
  PATTERN.module = 're';
  kindOf(PyPattern, PATTERN);
  class PyMatch extends Py {
    constructor(re, s, i, caps, kind) { super(); this.re = re; this.s = s; this.i = i; this.caps = caps; this.kind = kind; }
    number(g) {
      const n = typeof g === 'string' ? this.re.names.get(g) : isInt(g) ? Number(raw(g)) : undefined;
      if (n === undefined || n < 0 || n > this.re.groups) throw err('IndexError', 'no such group');
      return n;
    }
    group(g) { const v = this.caps[this.number(g)]; return v === undefined ? null : v; }
    span(g) {
      const n = this.number(g);
      if (this.caps[n] === undefined) return [-1, -1];
      let a = this.i, z = this.i + this.caps[0].length;
      if (n) {
        const re = this.re.re((this.kind === 'search' ? 'match' : this.kind) + '+d');
        re.lastIndex = this.i;
        [a, z] = re.exec(this.s).indices[n + (this.kind === 'rest' ? 1 : 0)];
      }
      return [place(this.s, a), place(this.s, z)];
    }
    repr() { return '<re.Match object; span=(' + this.span(0).join(', ') + '), match=' + slice(reprText(this.caps[0]), null, 50, null) + '>'; }
  }
  const MATCH = new PyClass('Match', T.object);
  MATCH.module = 're';
  kindOf(PyMatch, MATCH);

  // What a replacement says: text, and the groups in it.
  function template(t, re) {
    const out = [''];
    const text_ = (x) => { out[out.length - 1] += x; };
    const group_ = (n) => { if (n > re.groups) throw err('error', 'invalid group reference ' + n); out.push(n, ''); };
    for (let i = 0; i < t.length; i++) {
      if (t[i] !== '\\') { text_(t[i]); continue; }
      const rest = t.slice(i + 1);
      if (!rest) throw err('error', 'bad escape (end of pattern) at position ' + i);
      let m;
      if (rest[0] === 'g') {
        m = /^g<([^>]*)>/.exec(rest);
        if (!m) throw err('error', rest[1] === '<' ? 'missing >, unterminated name' : 'missing <');
        if (/^\d+$/.test(m[1])) group_(Number(m[1]));
        else if (re.names.has(m[1])) group_(re.names.get(m[1]));
        else if (/^[\p{L}_][\p{L}\p{N}_]*$/u.test(m[1])) throw say(new PyExc(X.IndexError, ['unknown group name ' + reprText(m[1])]));
        else throw err('error', m[1] ? 'bad character in group name ' + reprText(m[1]) : 'missing group name');
        i += m[0].length;
      } else if ((m = /^(?:0[0-7]{0,2}|[0-3][0-7]{2})/.exec(rest))) { text_(String.fromCharCode(Number.parseInt(m[0], 8))); i += m[0].length; }
      else if (/^[4-7][0-7]{2}/.test(rest)) throw err('error', 'octal escape value outside of range 0-0o377');
      else if ((m = /^\d\d?/.exec(rest))) { group_(Number(m[0])); i += m[0].length; }
      else {
        const v = { a: '\x07', b: '\b', f: '\f', n: '\n', r: '\r', t: '\t', v: '\v', '\\': '\\' }[rest[0]];
        if (v === undefined && /[A-Za-z]/.test(rest[0])) throw err('error', 'bad escape \\' + rest[0] + ' at position ' + i);
        text_(v === undefined ? '\\' + rest[0] : v);
        i++;
      }
    }
    return out;
  }
  const filled = (t, m) => t.map((x) => (typeof x === 'number' ? (m.caps[x] === undefined ? '' : m.caps[x]) : x)).join('');
  function substitute(re, repl, s, count) {
    needText(s, 'the string');
    const max = index(count);
    const t = typeof repl === 'string' ? template(repl, re) : null;
    let out = '';
    let i = 0;
    let n = 0;
    for (const m of re.all(s)) {
      if (max > 0 && n >= max) break;
      n++;
      out += s.slice(i, m.i);
      if (t) out += filled(t, m);
      else {
        const v = call(repl, [m]);
        if (v !== null) out += needText(v, 'what the function gives');
      }
      i = m.i + m.caps[0].length;
    }
    return [out + s.slice(i), n];
  }
  const text2 = (s) => { if (typeof s !== 'string') throw err('TypeError', 'expected string or bytes-like object, got ' + reprText(typeName(s))); return s; };
  const RE = {
    'search(string)': (re, s) => re.at('search', text2(s), 0),
    'match(string)': (re, s) => re.at('match', text2(s), 0),
    'fullmatch(string)': (re, s) => re.at('full', text2(s), 0),
    'findall(string)': (re, s) => Array.from(re.all(text2(s)), (m) => {
      const g = m.caps.map((x) => (x === undefined ? '' : x));
      return g.length === 1 ? g[0] : g.length === 2 ? g[1] : mkTuple(g.slice(1));
    }),
    'finditer(string)': (re, s) => new PyIter('callable_iterator', re.all(text2(s))),
    'split(string, maxsplit=0)': (re, s, n) => {
      const max = index(n);
      const out = [];
      let i = 0;
      let k = 0;
      for (const m of re.all(text2(s))) {
        if (max > 0 && k++ >= max) break;
        out.push(s.slice(i, m.i), ...m.caps.slice(1).map((x) => (x === undefined ? null : x)));
        i = m.i + m.caps[0].length;
      }
      out.push(s.slice(i));
      return out;
    },
    'sub(repl, string, count=0)': (re, r, s, n) => substitute(re, r, text2(s), n)[0],
    'subn(repl, string, count=0)': (re, r, s, n) => mkTuple(substitute(re, r, text2(s), n)),
  };
  methods(PATTERN, { ...RE, pattern: (re) => re.pattern, flags: (re) => re.flags | (re.flags & FLAG.A ? 0 : FLAG.U), groups: (re) => re.groups, groupindex: (re) => new PyDict(re.names) }, 'scanner');
  methods(MATCH, {
    'group(*groups)': (m, g) => (g.length === 0 ? m.caps[0] : g.length === 1 ? m.group(g[0]) : mkTuple(Array.from(g, (x) => m.group(x)))),
    'groups(default=None)': (m, d) => mkTuple(m.caps.slice(1).map((x) => (x === undefined ? d : x))),
    'groupdict(default=None)': (m, d) => new PyDict(Array.from(m.re.names, ([k, n]) => [k, m.caps[n] === undefined ? d : m.caps[n]])),
    'start(group=0, /)': (m, g) => m.span(g)[0],
    'end(group=0, /)': (m, g) => m.span(g)[1],
    'span(group=0, /)': (m, g) => mkTuple(m.span(g)),
    'expand(template)': (m, t) => filled(template(needText(t, 'the template'), m.re), m),
    string: (m) => m.s,
    re: (m) => m.re,
  }, 'pos endpos lastindex lastgroup regs');

  const patterns = new Map();
  function patternOf(p, flags) {
    const f = index(flags);
    if (p instanceof PyPattern) {
      if (f) throw err('ValueError', 'cannot process flags argument with a compiled pattern');
      return p;
    }
    if (typeof p !== 'string') throw err('TypeError', 'first argument must be string or compiled pattern');
    if (f & ~(2 | 8 | 16 | 32 | 64 | 256)) throw refused('This flag of a regular expression is not supported.');
    const key = f + ':' + p;
    if (!patterns.has(key)) {
      if (patterns.size > 500) patterns.clear();
      patterns.set(key, new PyPattern(p, f & ~32));
    }
    return patterns.get(key);
  }
  const reTable = {
    I: 2, IGNORECASE: 2, M: 8, MULTILINE: 8, S: 16, DOTALL: 16, U: 32, UNICODE: 32, X: 64, VERBOSE: 64, A: 256, ASCII: 256, NOFLAG: 0,
    error: REERR, Pattern: PATTERN, Match: MATCH,
    'compile(pattern, flags=0)': patternOf,
    'escape(pattern)': (s) => needText(s, 'the pattern').replace(/[()[\]{}?*+\-|^$\\.&~# \t\n\r\v\f]/g, '\\$&'),
    'purge()': () => null,
  };
  for (const key of Object.keys(RE)) {
    const f = RE[key];
    reTable[key.replace('(', '(pattern, ').replace(')', ', flags=0)')] = (p, ...rest) => f(patternOf(p, rest.pop()), ...rest);
  }
  module('re', reTable, 'L LOCALE DEBUG T TEMPLATE template Scanner RegexFlag');

  // ---- What the script's own code calls ----

  const noModule = (name) => say(new PyExc(X.ModuleNotFoundError, ["No module named '" + name + "' (it is not there in ZestSSH Python scripts)"]));
  const py = {
    b,
    noName: (name) => { throw err('NameError', "name '" + name + "' is not defined"); },
    unbound: (name, here) => {
      throw here
        ? err('UnboundLocalError', "cannot access local variable '" + name + "' where it is not associated with a value")
        : err('NameError', "cannot access free variable '" + name + "' where it is not associated with a value in enclosing scope");
    },
    ended, flush, raised, asserted, catches, caught, enter, exit, exitWith,
    float: flt,
    tuple: mkTuple,
    set: (items) => new PySet(items),
    dict: (pairs) => new PyDict(pairs),
    pairs: (x) => { if (!(x instanceof PyDict)) throw err('TypeError', "'" + typeName(x) + "' object is not a mapping"); return Array.from(x.map.values()); },
    kws: (x) => {
      if (!(x instanceof PyDict)) throw err('TypeError', 'argument after ** must be a mapping, not ' + typeName(x));
      return Array.from(x.map.values(), ([k, v]) => { if (typeof k !== 'string') throw err('TypeError', 'keywords must be strings'); return [k, v]; });
    },
    iter, unpack, format, str, repr, bool,
    generator: (g) => new PyIter('generator', g),
    ...OPS, neg, pos, invert, aug, eq, ne, lt,
    le: (x, y) => order('<=', x, y),
    gt: (x, y) => order('>', x, y),
    ge: (x, y) => order('>=', x, y),
    isIn,
    is: (x, y) => x === y || x instanceof PyFloat && y instanceof PyFloat && Object.is(x.v, y.v) && x === y,
    getattr, setattr, delattr, getitem, setitem, delitem, slice, setslice, delslice, call, callMethod,
    importModule: (name) => { if (!modules[name]) throw noModule(name); return modules[name]; },
    importName: (m, name) => {
      const v = own(m.d, name) ? m.d[name] : undefined;
      if (v !== undefined) return v;
      if (m.lacks && m.lacks.has(name)) throw say(new PyExc(X.ImportError, [m.name + '.' + name + ' is not supported in ZestSSH Python scripts']));
      throw say(new PyExc(X.ImportError, ["cannot import name '" + name + "' from '" + m.name + "'"]));
    },
    def, cls, clsDone, superOf,
  };
  Object.defineProperty(globalThis, '__py', { value: Object.freeze(py) });
})();
''';
