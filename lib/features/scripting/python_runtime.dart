/// Python 3 sandbox runtime prelude (`__py` + stdlib modules) executed inside QuickJS-ng
/// alongside `zest` and `crt` (6.0 plan item A3).
///
/// Every file operation in `open()` and `os`/`os.path` goes exclusively through the host-validated
/// `fso.*` calls backed by [ScriptFileGrant]. `time.sleep` goes through `crt.sleep` so Stop and
/// run timeout remain uncatchable and prompt.
String pythonRuntimeLayer() => _kPythonRuntimeJs;

const _kPythonRuntimeJs = r'''
(function() {
  const __sync = __zestCallSync;
  const __callHost = (name, args) => __sync(name, __stringify(args || {}));
  const __Error = Error;
  const __String = String;
  const __ArrayIsArray = Array.isArray;

  class PyFloat {
    constructor(v) {
      this.v = Number(v);
      this.__pyFloat = true;
    }
    valueOf() { return this.v; }
    toJSON() { return this.v; }
  }
  function isPyFloat(x) { return x instanceof PyFloat; }
  function mkFloat(v) { return new PyFloat(v); }
  function formatPyFloat(n) {
    if (Number.isNaN(n)) return 'nan';
    if (n === Infinity) return 'inf';
    if (n === -Infinity) return '-inf';
    if (Object.is(n, -0)) return '-0.0';
    const abs = Math.abs(n);
    if (abs >= 1e16 || (abs > 0 && abs < 1e-4)) {
      const exp = n.toExponential();
      const m = /^(-?\d+(?:\.\d+)?)e([+-])(\d+)$/.exec(exp);
      if (m) {
        const mant = m[1];
        const sign = m[2];
        const digits = m[3].length < 2 ? '0' + m[3] : m[3];
        return mant + 'e' + sign + digits;
      }
      return exp;
    }
    if (Number.isInteger(n)) return String(n) + '.0';
    return String(n);
  }

  class PyBaseException extends __Error {
    constructor(...args) {
      const text = args.length === 0 ? '' : (args.length === 1 ? __pyStrSafe(args[0]) : __pyTupleStr(args));
      super(text);
      this.args = args;
      this.name = new.target.__pyName || new.target.name || 'BaseException';
      this.pyType = this.name;
    }
    __str__() {
      if (this.args.length === 0) return '';
      if (this.args.length === 1) return __py.str(this.args[0]);
      return __py.str(makeTuple(this.args));
    }
  }
  PyBaseException.__pyName = 'BaseException';

  function __pyStrSafe(v) {
    if (typeof v === 'string') return v;
    if (v === null || v === undefined) return 'None';
    if (v instanceof PyFloat) return formatPyFloat(v.v);
    return String(v);
  }
  function __pyTupleStr(items) {
    return '(' + items.map((x) => typeof x === 'string' ? "'" + x + "'" : __pyStrSafe(x)).join(', ') + ')';
  }

  function makeExcClass(name, ParentCls, customStr) {
    class Sub extends ParentCls {
      constructor(...args) {
        super(...args);
        this.name = name;
        this.pyType = name;
      }
    }
    if (customStr) {
      Sub.prototype.__str__ = customStr;
    }
    Sub.__pyName = name;
    const factory = function(...args) { return new Sub(...args); };
    factory.__cls = Sub;
    factory.__pyName = name;
    return factory;
  }

  const BaseException = (function() {
    const f = function(...args) { return new PyBaseException(...args); };
    f.__cls = PyBaseException;
    f.__pyName = 'BaseException';
    return f;
  })();
  const SystemExit = makeExcClass('SystemExit', PyBaseException);
  const KeyboardInterrupt = makeExcClass('KeyboardInterrupt', PyBaseException);
  const Exception = makeExcClass('Exception', PyBaseException);
  const LookupError = makeExcClass('LookupError', Exception.__cls);
  const KeyError = makeExcClass('KeyError', LookupError.__cls, function() {
    if (this.args.length === 1) return __py.repr(this.args[0]);
    if (this.args.length === 0) return '';
    return __py.str(makeTuple(this.args));
  });
  const IndexError = makeExcClass('IndexError', LookupError.__cls);
  const ArithmeticError = makeExcClass('ArithmeticError', Exception.__cls);
  const ZeroDivisionError = makeExcClass('ZeroDivisionError', ArithmeticError.__cls);
  const ValueError = makeExcClass('ValueError', Exception.__cls);
  const TypeError = makeExcClass('TypeError', Exception.__cls);
  const RuntimeError = makeExcClass('RuntimeError', Exception.__cls);
  const NotImplementedError = makeExcClass('NotImplementedError', RuntimeError.__cls);
  const OSError = makeExcClass('OSError', Exception.__cls);
  const FileNotFoundError = makeExcClass('FileNotFoundError', OSError.__cls);
  const PermissionError = makeExcClass('PermissionError', OSError.__cls);
  const AttributeError = makeExcClass('AttributeError', Exception.__cls);
  const NameError = makeExcClass('NameError', Exception.__cls);
  const StopIteration = makeExcClass('StopIteration', Exception.__cls);
  const AssertionError = makeExcClass('AssertionError', Exception.__cls);
  const ImportError = makeExcClass('ImportError', Exception.__cls);
  const UnsupportedOperation = makeExcClass('UnsupportedOperation', OSError.__cls);

  const __excMap = {
    BaseException, SystemExit, KeyboardInterrupt, Exception, LookupError, KeyError, IndexError,
    ArithmeticError, ZeroDivisionError, ValueError, TypeError, RuntimeError, NotImplementedError,
    OSError, FileNotFoundError, PermissionError, AttributeError, NameError, StopIteration,
    AssertionError, ImportError, UnsupportedOperation,
  };

  function PyError(type, message) {
    const factory = __excMap[type] || RuntimeError;
    if (type === 'KeyError') {
      // Preserve raw key when message already passed, or wrap cleanly.
      return message === undefined ? factory() : factory(message);
    }
    return message === undefined ? factory() : factory(message);
  }

  class PyTuple extends Array {
    constructor(...items) {
      super(...items);
      this.__pyTuple = true;
    }
  }
  function makeTuple(items) {
    const t = new PyTuple();
    for (let i = 0; i < items.length; i++) t.push(items[i]);
    return t;
  }

  class PyDict {
    constructor(entries) {
      this.__map = new Map();
      this.__pyDict = true;
      if (entries) {
        if (entries instanceof PyDict) {
          for (const [k, v] of entries.__map.entries()) this.__map.set(k, v);
        } else if (__ArrayIsArray(entries)) {
          for (const pair of entries) this.set(pair[0], pair[1]);
        } else if (typeof entries === 'object') {
          for (const k of Object.keys(entries)) this.set(k, entries[k]);
        }
      }
    }
    _key(k) {
      if (k instanceof PyFloat) {
        if (Number.isInteger(k.v)) return 'n:' + (Object.is(k.v, -0) ? '0' : String(k.v));
        return 'n:' + String(k.v);
      }
      if (typeof k === 'bigint') return 'n:' + k.toString();
      if (typeof k === 'number') return 'n:' + (Object.is(k, -0) ? '0' : String(k));
      if (typeof k === 'boolean') return 'n:' + (k ? '1' : '0');
      if (typeof k === 'string') return 's:' + k;
      if (k === null || k === undefined) return 'none';
      if (k instanceof PyTuple) return 't:' + JSON.stringify(Array.from(k));
      throw new PyError('TypeError', 'unhashable type');
    }
    set(k, v) { this.__map.set(this._key(k), [k, v]); return this; }
    get(k, defVal) {
      const e = this.__map.get(this._key(k));
      return e ? e[1] : (defVal === undefined ? null : defVal);
    }
    getStrict(k) {
      const e = this.__map.get(this._key(k));
      if (!e) throw KeyError(k);
      return e[1];
    }
    has(k) { return this.__map.has(this._key(k)); }
    del(k) {
      const hk = this._key(k);
      if (!this.__map.has(hk)) throw KeyError(k);
      this.__map.delete(hk);
    }
    pop(k, defVal) {
      const hk = this._key(k);
      const e = this.__map.get(hk);
      if (!e) {
        if (arguments.length >= 2) return defVal;
        throw KeyError(k);
      }
      this.__map.delete(hk);
      return e[1];
    }
    setdefault(k, defVal) {
      const hk = this._key(k);
      const e = this.__map.get(hk);
      if (e) return e[1];
      const val = defVal === undefined ? null : defVal;
      this.__map.set(hk, [k, val]);
      return val;
    }
    keys() { return Array.from(this.__map.values(), (e) => e[0]); }
    values() { return Array.from(this.__map.values(), (e) => e[1]); }
    items() { return Array.from(this.__map.values(), (e) => makeTuple([e[0], e[1]])); }
    update(other) {
      if (!other) return;
      if (other instanceof PyDict) {
        for (const [k, v] of other.__map.values()) this.set(k, v);
      } else if (__ArrayIsArray(other)) {
        for (const pair of other) this.set(pair[0], pair[1]);
      } else if (typeof other === 'object') {
        for (const k of Object.keys(other)) this.set(k, other[k]);
      }
    }
    clear() { this.__map.clear(); }
    copy() { return new PyDict(this); }
    get size() { return this.__map.size; }
    [Symbol.iterator]() { return this.keys()[Symbol.iterator](); }
  }

  class PySet {
    constructor(items) {
      this.__map = new Map();
      this.__pySet = true;
      if (items !== undefined && items !== null) {
        for (const v of __py.iter(items)) this.add(v);
      }
    }
    _key(k) { return PyDict.prototype._key(k); }
    add(v) { this.__map.set(this._key(v), v); }
    remove(v) {
      const hk = this._key(v);
      if (!this.__map.has(hk)) throw new PyError('KeyError', __py.repr(v));
      this.__map.delete(hk);
    }
    discard(v) { this.__map.delete(this._key(v)); }
    has(v) { return this.__map.has(this._key(v)); }
    clear() { this.__map.clear(); }
    copy() { return new PySet(this.values()); }
    values() { return Array.from(this.__map.values()); }
    union(other) {
      const out = this.copy();
      for (const v of __py.iter(other)) out.add(v);
      return out;
    }
    intersection(other) {
      const o = other instanceof PySet ? other : new PySet(other);
      const out = new PySet();
      for (const v of this.values()) if (o.has(v)) out.add(v);
      return out;
    }
    difference(other) {
      const o = other instanceof PySet ? other : new PySet(other);
      const out = new PySet();
      for (const v of this.values()) if (!o.has(v)) out.add(v);
      return out;
    }
    get size() { return this.__map.size; }
    [Symbol.iterator]() { return this.values()[Symbol.iterator](); }
  }

  function isIntVal(x) {
    return typeof x === 'bigint' || typeof x === 'boolean' || (typeof x === 'number' && Number.isInteger(x));
  }
  function isNumVal(x) {
    return x instanceof PyFloat || typeof x === 'number' || typeof x === 'bigint' || typeof x === 'boolean';
  }
  function toNum(x) {
    if (x instanceof PyFloat) return x.v;
    if (typeof x === 'boolean') return x ? 1 : 0;
    if (typeof x === 'bigint') return Number(x);
    return x;
  }
  function toBig(x) {
    if (typeof x === 'bigint') return x;
    if (typeof x === 'boolean') return x ? 1n : 0n;
    if (typeof x === 'number' && Number.isInteger(x)) return BigInt(x);
    throw new PyError('TypeError', 'expected integer');
  }
  function maybeDemoteBig(b) {
    if (b >= -9007199254740991n && b <= 9007199254740991n) return Number(b);
    return b;
  }
  function needsBig(a, b) {
    return typeof a === 'bigint' || typeof b === 'bigint';
  }

  // Exact IEEE-754 binary64 rational banker's rounding (matches CPython round(2.675, 2) == 2.67).
  function exactFloatRound(n, ndigits) {
    if (!Number.isFinite(n) || n === 0) return n;
    const neg = n < 0;
    const absN = Math.abs(n);
    const buf = new ArrayBuffer(8);
    const dv = new DataView(buf);
    dv.setFloat64(0, absN, false);
    const hi = dv.getUint32(0, false);
    const lo = dv.getUint32(4, false);
    const expBits = (hi >>> 20) & 0x7ff;
    const mantHi = hi & 0xfffff;
    let mant;
    let exp2;
    if (expBits === 0) {
      mant = (BigInt(mantHi) << 32n) | BigInt(lo);
      exp2 = -1074;
    } else {
      mant = ((1n << 52n) | (BigInt(mantHi) << 32n) | BigInt(lo));
      exp2 = expBits - 1023 - 52;
    }
    // Exact value is mant * 2^exp2. Multiply by 10^ndigits as rational num/den.
    let num = mant;
    let den = 1n;
    if (exp2 >= 0) { num <<= BigInt(exp2); } else { den <<= BigInt(-exp2); }
    const d = ndigits === undefined || ndigits === null ? 0 : Math.trunc(toNum(ndigits));
    if (d >= 0) { num *= 10n ** BigInt(d); } else { den *= 10n ** BigInt(-d); }
    let q = num / den;
    const r = num % den;
    const twice = r * 2n;
    if (twice > den || (twice === den && (q & 1n) === 1n)) {
      q += 1n;
    }
    if (ndigits === undefined || ndigits === null) {
      const signed = neg ? -q : q;
      return maybeDemoteBig(signed);
    }
    const factor = Math.pow(10, d);
    const val = d >= 0 ? Number(q) / factor : Number(q * (10n ** BigInt(-d)));
    return neg ? (val === 0 ? -0.0 : -val) : val;
  }

  function bankerRound(val, ndigits) {
    const hasN = ndigits !== undefined && ndigits !== null;
    if (isIntVal(val)) {
      const bv = toBig(val);
      if (!hasN || toNum(ndigits) >= 0) return maybeDemoteBig(bv);
      const factor = 10n ** BigInt(-Math.trunc(toNum(ndigits)));
      const q = bv / factor;
      const r = bv % factor;
      const absR = r < 0n ? -r : r;
      const twice = absR * 2n;
      const sign = bv < 0n ? -1n : 1n;
      if (twice > factor || (twice === factor && (q % 2n !== 0n))) return maybeDemoteBig((q + sign) * factor);
      return maybeDemoteBig(q * factor);
    }
    const n = toNum(val);
    const out = exactFloatRound(n, hasN ? ndigits : undefined);
    return hasN ? mkFloat(out) : out;
  }

  function formatPercent(fmt, arg) {
    const vals = (arg instanceof PyTuple) ? Array.from(arg) : [arg];
    const isMap = arg instanceof PyDict;
    let idx = 0;
    return fmt.replace(/%(?:\(([^)]+)\))?([#0\- +]*)(\d+)?(?:\.(\d+))?([diouxXeEfFgGcrs%])/g, (_, key, flags, width, prec, spec) => {
      if (spec === '%') return '%';
      const v = key !== undefined
        ? (isMap ? arg.getStrict(key) : arg[key])
        : vals[idx++];
      let out;
      if (spec === 's') out = __py.str(v);
      else if (spec === 'r') out = __py.repr(v);
      else if (spec === 'd' || spec === 'i' || spec === 'u') out = String(typeof v === 'bigint' ? v : Math.trunc(toNum(v)));
      else if (spec === 'x') out = (typeof v === 'bigint' ? v : Math.trunc(toNum(v))).toString(16);
      else if (spec === 'X') out = (typeof v === 'bigint' ? v : Math.trunc(toNum(v))).toString(16).toUpperCase();
      else if (spec === 'o') out = (typeof v === 'bigint' ? v : Math.trunc(toNum(v))).toString(8);
      else if (spec === 'f' || spec === 'F') out = toNum(v).toFixed(prec !== undefined ? Number(prec) : 6);
      else if (spec === 'c') out = typeof v === 'string' ? v[0] : String.fromCodePoint(toNum(v));
      else out = __py.str(v);
      const w = width ? Number(width) : 0;
      if (w > out.length) {
        const pad = flags.includes('0') && !flags.includes('-') ? '0' : ' ';
        out = flags.includes('-') ? out.padEnd(w, ' ') : out.padStart(w, pad);
      }
      return out;
    });
  }

  function formatSpec(val, spec) {
    if (!spec) return __py.str(val);
    const m = /^(?:([^<>=^])?([<>=^]))?([+\- ])?(#)?(0)?(\d+)?(,)?(?:\.(\d+))?([bcdeEfFgGnosxX%])?$/.exec(spec);
    if (!m) return __py.str(val);
    let [, fill, align, sign, alt, zero, widthStr, comma, precStr, type] = m;
    const width = widthStr ? Number(widthStr) : 0;
    const prec = precStr !== undefined ? Number(precStr) : undefined;
    let out;
    if (type === 'f' || type === 'F') {
      out = toNum(val).toFixed(prec !== undefined ? prec : 6);
    } else if (type === 'd') {
      out = String(typeof val === 'bigint' ? val : Math.trunc(toNum(val)));
    } else if (type === 'x') {
      out = (typeof val === 'bigint' ? val : Math.trunc(toNum(val))).toString(16);
      if (alt) out = '0x' + out;
    } else if (type === 'X') {
      out = (typeof val === 'bigint' ? val : Math.trunc(toNum(val))).toString(16).toUpperCase();
      if (alt) out = '0X' + out;
    } else if (type === 'b') {
      out = (typeof val === 'bigint' ? val : Math.trunc(toNum(val))).toString(2);
      if (alt) out = '0b' + out;
    } else if (type === 'o') {
      out = (typeof val === 'bigint' ? val : Math.trunc(toNum(val))).toString(8);
      if (alt) out = '0o' + out;
    } else if (type === '%') {
      out = (toNum(val) * 100).toFixed(prec !== undefined ? prec : 6) + '%';
    } else if (type === 's' || !type) {
      out = __py.str(val);
      if (prec !== undefined && typeof val === 'string') out = Array.from(out).slice(0, prec).join('');
    } else {
      out = __py.str(val);
    }
    if (comma && (typeof val === 'number' || typeof val === 'bigint')) {
      const parts = out.split('.');
      parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ',');
      out = parts.join('.');
    }
    if (sign === '+' && (typeof val === 'number' || typeof val === 'bigint') && !out.startsWith('-')) {
      out = '+' + out;
    }
    if (width > out.length) {
      const padChar = fill || (zero ? '0' : ' ');
      const dir = align || ((typeof val === 'number' || typeof val === 'bigint') ? '>' : '<');
      const needed = width - out.length;
      if (dir === '<') out = out + padChar.repeat(needed);
      else if (dir === '>') out = padChar.repeat(needed) + out;
      else if (dir === '^') {
        const left = Math.floor(needed / 2);
        out = padChar.repeat(left) + out + padChar.repeat(needed - left);
      } else {
        out = padChar.repeat(needed) + out;
      }
    }
    return out;
  }

  const __py = {
    PyError,
    PyFloat,
    PyTuple,
    PyDict,
    PySet,
    BaseException,
    SystemExit,
    KeyboardInterrupt,
    Exception,
    LookupError,
    KeyError,
    IndexError,
    ArithmeticError,
    ZeroDivisionError,
    ValueError,
    TypeError,
    RuntimeError,
    NotImplementedError,
    OSError,
    FileNotFoundError,
    PermissionError,
    AttributeError,
    NameError,
    StopIteration,
    AssertionError,
    ImportError,
    UnsupportedOperation,
    excMatches(exc, types) {
      if (!exc) return false;
      if (typeof globalThis.__CrtQuitSignal === 'function' && exc instanceof globalThis.__CrtQuitSignal) return false;
      for (const t of types) {
        if (!t) continue;
        if (t.__cls && exc instanceof t.__cls) return true;
        if (typeof t === 'function' && exc instanceof t) return true;
        if (typeof t === 'string' && (exc.name === t || exc.pyType === t)) return true;
      }
      return false;
    },
    tuple: (items) => makeTuple(items ? Array.from(__py.iter(items)) : []),
    dict: (entries) => new PyDict(entries),
    set: (items) => new PySet(items),
    list: (items) => (items === undefined ? [] : Array.from(__py.iter(items))),

    bool(x) {
      if (x === null || x === undefined || x === false || x === 0 || x === 0n || x === '') return false;
      if (x instanceof PyFloat) return x.v !== 0;
      if (typeof x === 'number' && Number.isNaN(x)) return true;
      if (__ArrayIsArray(x)) return x.length > 0;
      if (x instanceof PyDict || x instanceof PySet) return x.size > 0;
      if (typeof x === 'object' && typeof x.__bool__ === 'function') return !!x.__bool__();
      if (typeof x === 'object' && typeof x.__len__ === 'function') return x.__len__() > 0;
      return true;
    },

    len(x) {
      if (typeof x === 'string') return Array.from(x).length;
      if (__ArrayIsArray(x)) return x.length;
      if (x instanceof PyDict || x instanceof PySet) return x.size;
      if (x && typeof x.__len__ === 'function') return x.__len__();
      throw new PyError('TypeError', 'object has no len()');
    },

    iter(x) {
      if (typeof x === 'string') return Array.from(x);
      if (__ArrayIsArray(x)) return x;
      if (x instanceof PyDict) return x.keys();
      if (x instanceof PySet) return x.values();
      if (x && typeof x[Symbol.iterator] === 'function') return x;
      throw new PyError('TypeError', 'object is not iterable');
    },

    str(x) {
      if (x === null || x === undefined) return 'None';
      if (x === true) return 'True';
      if (x === false) return 'False';
      if (typeof x === 'string') return x;
      if (x instanceof PyFloat) return formatPyFloat(x.v);
      if (typeof x === 'bigint') return x.toString();
      if (typeof x === 'number') {
        if (Object.is(x, -0)) return '0';
        return String(x);
      }
      if (x instanceof PyTuple) {
        if (x.length === 0) return '()';
        if (x.length === 1) return '(' + __py.repr(x[0]) + ',)';
        return '(' + x.map(__py.repr).join(', ') + ')';
      }
      if (__ArrayIsArray(x)) return '[' + x.map(__py.repr).join(', ') + ']';
      if (x instanceof PyDict) {
        return '{' + x.items().map((p) => __py.repr(p[0]) + ': ' + __py.repr(p[1])).join(', ') + '}';
      }
      if (x instanceof PySet) {
        if (x.size === 0) return 'set()';
        return '{' + x.values().map(__py.repr).join(', ') + '}';
      }
      if (typeof x === 'object' && typeof x.__str__ === 'function') return __String(x.__str__());
      return __String(x);
    },

    repr(x) {
      if (typeof x === 'string') {
        const escaped = x
          .replace(/\\/g, '\\\\')
          .replace(/\n/g, '\\n')
          .replace(/\r/g, '\\r')
          .replace(/\t/g, '\\t');
        if (escaped.includes("'") && !escaped.includes('"')) return '"' + escaped + '"';
        return "'" + escaped.replace(/'/g, "\\'") + "'";
      }
      return __py.str(x);
    },

    formatSpec,

    add(a, b) {
      if (typeof a === 'string' && typeof b === 'string') return a + b;
      if (a instanceof PyTuple && b instanceof PyTuple) return makeTuple([...a, ...b]);
      if (__ArrayIsArray(a) && __ArrayIsArray(b) && !(a instanceof PyTuple) && !(b instanceof PyTuple)) return [...a, ...b];
      if (isPyFloat(a) || isPyFloat(b)) return mkFloat(toNum(a) + toNum(b));
      if (needsBig(a, b)) {
        if (isIntVal(a) && isIntVal(b)) return maybeDemoteBig(toBig(a) + toBig(b));
        return mkFloat(toNum(a) + toNum(b));
      }
      if (isNumVal(a) && isNumVal(b)) {
        const res = toNum(a) + toNum(b);
        if (isIntVal(a) && isIntVal(b)) {
          if (!Number.isSafeInteger(res)) return toBig(a) + toBig(b);
          return Object.is(res, -0) ? 0 : res;
        }
        return mkFloat(res);
      }
      throw new PyError('TypeError', 'unsupported operand type(s) for +');
    },

    sub(a, b) {
      if (a instanceof PySet && b instanceof PySet) return a.difference(b);
      if (isPyFloat(a) || isPyFloat(b)) return mkFloat(toNum(a) - toNum(b));
      if (needsBig(a, b)) {
        if (isIntVal(a) && isIntVal(b)) return maybeDemoteBig(toBig(a) - toBig(b));
        return mkFloat(toNum(a) - toNum(b));
      }
      const res = toNum(a) - toNum(b);
      if (isIntVal(a) && isIntVal(b)) {
        if (!Number.isSafeInteger(res)) return toBig(a) - toBig(b);
        return Object.is(res, -0) ? 0 : res;
      }
      return mkFloat(res);
    },

    mul(a, b) {
      if (typeof a === 'string' && isIntVal(b)) return toNum(b) <= 0 ? '' : a.repeat(toNum(b));
      if (typeof b === 'string' && isIntVal(a)) return toNum(a) <= 0 ? '' : b.repeat(toNum(a));
      if (__ArrayIsArray(a) && isIntVal(b)) {
        const n = toNum(b);
        const out = [];
        for (let i = 0; i < n; i++) out.push(...a);
        return a instanceof PyTuple ? makeTuple(out) : out;
      }
      if (__ArrayIsArray(b) && isIntVal(a)) return __py.mul(b, a);
      if (isPyFloat(a) || isPyFloat(b)) return mkFloat(toNum(a) * toNum(b));
      if (needsBig(a, b)) {
        if (isIntVal(a) && isIntVal(b)) return maybeDemoteBig(toBig(a) * toBig(b));
        return mkFloat(toNum(a) * toNum(b));
      }
      const res = toNum(a) * toNum(b);
      if (isIntVal(a) && isIntVal(b)) {
        if (!Number.isSafeInteger(res)) return toBig(a) * toBig(b);
        return Object.is(res, -0) ? 0 : res;
      }
      return mkFloat(res);
    },

    truediv(a, b) {
      const nb = toNum(b);
      if (nb === 0) throw new PyError('ZeroDivisionError', 'division by zero');
      return mkFloat(toNum(a) / nb);
    },

    floordiv(a, b) {
      if (isIntVal(a) && isIntVal(b)) {
        const ba = toBig(a);
        const bb = toBig(b);
        if (bb === 0n) throw new PyError('ZeroDivisionError', 'integer division or modulo by zero');
        let q = ba / bb;
        const r = ba % bb;
        if (r !== 0n && ((r < 0n) !== (bb < 0n))) q -= 1n;
        return maybeDemoteBig(q);
      }
      const nb = toNum(b);
      if (nb === 0) throw new PyError('ZeroDivisionError', 'float floor division by zero');
      return mkFloat(Math.floor(toNum(a) / nb));
    },

    mod(a, b) {
      if (typeof a === 'string') return formatPercent(a, b);
      if (isIntVal(a) && isIntVal(b)) {
        const ba = toBig(a);
        const bb = toBig(b);
        if (bb === 0n) throw new PyError('ZeroDivisionError', 'integer division or modulo by zero');
        let r = ba % bb;
        if (r !== 0n && ((r < 0n) !== (bb < 0n))) r += bb;
        return maybeDemoteBig(r);
      }
      const na = toNum(a);
      const nb = toNum(b);
      if (nb === 0) throw new PyError('ZeroDivisionError', 'float modulo');
      return mkFloat(((na % nb) + nb) % nb);
    },

    pow(a, b) {
      if (isIntVal(a) && isIntVal(b)) {
        const bb = toBig(b);
        if (bb >= 0n) {
          return maybeDemoteBig(toBig(a) ** bb);
        }
      }
      return mkFloat(Math.pow(toNum(a), toNum(b)));
    },

    bitOr(a, b) {
      if (a instanceof PySet && b instanceof PySet) return a.union(b);
      if (a instanceof PyDict && b instanceof PyDict) { const d = a.copy(); d.update(b); return d; }
      return maybeDemoteBig(toBig(a) | toBig(b));
    },
    bitAnd(a, b) {
      if (a instanceof PySet && b instanceof PySet) return a.intersection(b);
      return maybeDemoteBig(toBig(a) & toBig(b));
    },
    bitXor(a, b) { return maybeDemoteBig(toBig(a) ^ toBig(b)); },
    lshift(a, b) { return maybeDemoteBig(toBig(a) << toBig(b)); },
    rshift(a, b) { return maybeDemoteBig(toBig(a) >> toBig(b)); },

    eq(a, b) {
      if (a === b) return true;
      if (a === null || b === null || a === undefined || b === undefined) return a === b;
      if (isNumVal(a) && isNumVal(b)) {
        if (isIntVal(a) && isIntVal(b)) return toBig(a) === toBig(b);
        return toNum(a) === toNum(b);
      }
      if ((a instanceof PyTuple) !== (b instanceof PyTuple)) return false;
      if (__ArrayIsArray(a) && __ArrayIsArray(b)) {
        if (a.length !== b.length) return false;
        for (let i = 0; i < a.length; i++) if (!__py.eq(a[i], b[i])) return false;
        return true;
      }
      if (a instanceof PyDict && b instanceof PyDict) {
        if (a.size !== b.size) return false;
        for (const [k, v] of a.__map.values()) {
          if (!b.has(k) || !__py.eq(v, b.get(k))) return false;
        }
        return true;
      }
      if (a instanceof PySet && b instanceof PySet) {
        if (a.size !== b.size) return false;
        for (const v of a.values()) if (!b.has(v)) return false;
        return true;
      }
      return false;
    },

    cmp(a, b) {
      if (isNumVal(a) && isNumVal(b)) {
        if (isIntVal(a) && isIntVal(b)) {
          const ba = toBig(a), bb = toBig(b);
          return ba < bb ? -1 : (ba > bb ? 1 : 0);
        }
        const na = toNum(a), nb = toNum(b);
        return na < nb ? -1 : (na > nb ? 1 : 0);
      }
      if (typeof a === 'string' && typeof b === 'string') return a < b ? -1 : (a > b ? 1 : 0);
      if (__ArrayIsArray(a) && __ArrayIsArray(b)) {
        const len = Math.min(a.length, b.length);
        for (let i = 0; i < len; i++) {
          const c = __py.cmp(a[i], b[i]);
          if (c !== 0) return c;
        }
        return a.length < b.length ? -1 : (a.length > b.length ? 1 : 0);
      }
      throw new PyError('TypeError', 'not supported between instances');
    },
    lt(a, b) { return __py.cmp(a, b) < 0; },
    le(a, b) { return __py.cmp(a, b) <= 0; },
    gt(a, b) { return __py.cmp(a, b) > 0; },
    ge(a, b) { return __py.cmp(a, b) >= 0; },

    contains(container, item) {
      if (typeof container === 'string') {
        if (typeof item !== 'string') throw new PyError('TypeError', "'in <string>' requires string as left operand");
        return container.includes(item);
      }
      if (container instanceof PyDict) return container.has(item);
      if (container instanceof PySet) return container.has(item);
      if (__ArrayIsArray(container)) return container.some((x) => __py.eq(x, item));
      throw new PyError('TypeError', 'argument is not iterable');
    },

    getitem(obj, idx) {
      if (obj instanceof PyDict) return obj.getStrict(idx);
      if (typeof obj === 'string') {
        const cps = Array.from(obj);
        let i = toNum(idx);
        if (i < 0) i += cps.length;
        if (i < 0 || i >= cps.length) throw new PyError('IndexError', 'string index out of range');
        return cps[i];
      }
      if (__ArrayIsArray(obj)) {
        let i = toNum(idx);
        if (i < 0) i += obj.length;
        if (i < 0 || i >= obj.length) throw new PyError('IndexError', 'list index out of range');
        return obj[i];
      }
      if (obj && typeof obj === 'object') return obj[idx];
      throw new PyError('TypeError', 'object is not subscriptable');
    },

    setitem(obj, idx, val) {
      if (obj instanceof PyDict) { obj.set(idx, val); return; }
      if (__ArrayIsArray(obj)) {
        if (obj instanceof PyTuple) throw new PyError('TypeError', "'tuple' object does not support item assignment");
        let i = toNum(idx);
        if (i < 0) i += obj.length;
        if (i < 0 || i >= obj.length) throw new PyError('IndexError', 'list assignment index out of range');
        obj[i] = val;
        return;
      }
      obj[idx] = val;
    },

    delitem(obj, idx) {
      if (obj instanceof PyDict) { obj.del(idx); return; }
      if (__ArrayIsArray(obj)) {
        let i = toNum(idx);
        if (i < 0) i += obj.length;
        if (i < 0 || i >= obj.length) throw new PyError('IndexError', 'list index out of range');
        obj.splice(i, 1);
        return;
      }
      delete obj[idx];
    },

    slice(obj, start, stop, step) {
      const st = (step === undefined || step === null) ? 1 : toNum(step);
      if (st === 0) throw new PyError('ValueError', 'slice step cannot be zero');
      const isStr = typeof obj === 'string';
      const seq = isStr ? Array.from(obj) : obj;
      const len = seq.length;
      let a, b;
      if (st > 0) {
        a = (start === undefined || start === null) ? 0 : toNum(start);
        b = (stop === undefined || stop === null) ? len : toNum(stop);
        if (a < 0) a = Math.max(0, a + len); else a = Math.min(len, a);
        if (b < 0) b = Math.max(0, b + len); else b = Math.min(len, b);
      } else {
        a = (start === undefined || start === null) ? len - 1 : toNum(start);
        b = (stop === undefined || stop === null) ? -1 : toNum(stop);
        if (a < 0) a += len; if (a >= len) a = len - 1;
        if (stop !== undefined && stop !== null && b < 0) b += len;
        if (b < -1) b = -1;
      }
      const out = [];
      if (st > 0) {
        for (let i = a; i < b; i += st) out.push(seq[i]);
      } else {
        for (let i = a; i > b; i += st) out.push(seq[i]);
      }
      if (isStr) return out.join('');
      if (obj instanceof PyTuple) return makeTuple(out);
      return out;
    },

    // Method dispatch helper for str, list, dict, set, and regular JS/crt objects.
    callMethod(obj, name, args, kwargs) {
      if (obj === null || obj === undefined) {
        throw new PyError('AttributeError', "'NoneType' object has no attribute '" + name + "'");
      }
      if (typeof obj === 'string') {
        return __pyStrMethod(obj, name, args, kwargs);
      }
      if (__ArrayIsArray(obj) && !(obj instanceof PyTuple)) {
        return __pyListMethod(obj, name, args, kwargs);
      }
      if (obj instanceof PyTuple) {
        if (name === 'count') return obj.filter((x) => __py.eq(x, args[0])).length;
        if (name === 'index') {
          const i = obj.findIndex((x) => __py.eq(x, args[0]));
          if (i < 0) throw new PyError('ValueError', 'tuple.index(x): x not in tuple');
          return i;
        }
      }
      if (obj instanceof PyDict) {
        if (typeof obj[name] === 'function') return obj[name](...args);
      }
      if (obj instanceof PySet) {
        if (typeof obj[name] === 'function') return obj[name](...args);
      }
      const fn = obj[name];
      if (typeof fn !== 'function') {
        throw new PyError('AttributeError', "object has no callable attribute '" + name + "'");
      }
      if (kwargs && Object.keys(kwargs).length > 0 && fn.__pyKw) {
        return fn.call(obj, ...args, { __kw: kwargs });
      }
      return fn.apply(obj, args);
    },

    print(...rawArgs) {
      let sep = ' ';
      let end = '\n';
      let items = rawArgs;
      if (rawArgs.length > 0 && rawArgs[rawArgs.length - 1] && rawArgs[rawArgs.length - 1].__kw) {
        const kw = rawArgs[rawArgs.length - 1].__kw;
        items = rawArgs.slice(0, -1);
        if (kw.sep !== undefined && kw.sep !== null) sep = __py.str(kw.sep);
        if (kw.end !== undefined && kw.end !== null) end = __py.str(kw.end);
      }
      const line = items.map(__py.str).join(sep);
      console.log(end === '\n' ? line : line + end);
      return null;
    },

    range(...args) {
      let start = 0, stop = 0, step = 1;
      if (args.length === 1) { stop = toNum(args[0]); }
      else if (args.length === 2) { start = toNum(args[0]); stop = toNum(args[1]); }
      else if (args.length === 3) { start = toNum(args[0]); stop = toNum(args[1]); step = toNum(args[2]); }
      else throw new PyError('TypeError', 'range expected 1 to 3 arguments');
      if (step === 0) throw new PyError('ValueError', 'range() arg 3 must not be zero');
      const out = [];
      if (step > 0) { for (let i = start; i < stop; i += step) out.push(i); }
      else { for (let i = start; i > stop; i += step) out.push(i); }
      return out;
    },

    enumerate(iterable, start) {
      let idx = start === undefined ? 0 : toNum(start);
      const out = [];
      for (const item of __py.iter(iterable)) out.push(makeTuple([idx++, item]));
      return out;
    },

    zip(...iterables) {
      const lists = iterables.map((it) => Array.from(__py.iter(it)));
      if (lists.length === 0) return [];
      const minLen = Math.min(...lists.map((l) => l.length));
      const out = [];
      for (let i = 0; i < minLen; i++) out.push(makeTuple(lists.map((l) => l[i])));
      return out;
    },

    sorted(iterable, kw) {
      const arr = Array.from(__py.iter(iterable));
      const keyFn = kw && kw.key ? kw.key : null;
      const rev = kw && kw.reverse ? true : false;
      arr.sort((a, b) => {
        const ka = keyFn ? keyFn(a) : a;
        const kb = keyFn ? keyFn(b) : b;
        const c = __py.cmp(ka, kb);
        return rev ? -c : c;
      });
      return arr;
    },

    reversed(iterable) { return Array.from(__py.iter(iterable)).reverse(); },
    map(fn, iterable) { return Array.from(__py.iter(iterable), (x) => fn(x)); },
    filter(fn, iterable) {
      const pred = fn === null ? __py.bool : fn;
      return Array.from(__py.iter(iterable)).filter((x) => __py.bool(pred(x)));
    },
    sum(iterable, start) {
      let acc = start === undefined ? 0 : start;
      for (const x of __py.iter(iterable)) acc = __py.add(acc, x);
      return acc;
    },
    min(...args) {
      const items = args.length === 1 ? Array.from(__py.iter(args[0])) : args;
      if (items.length === 0) throw new PyError('ValueError', 'min() arg is an empty sequence');
      let best = items[0];
      for (let i = 1; i < items.length; i++) if (__py.lt(items[i], best)) best = items[i];
      return best;
    },
    max(...args) {
      const items = args.length === 1 ? Array.from(__py.iter(args[0])) : args;
      if (items.length === 0) throw new PyError('ValueError', 'max() arg is an empty sequence');
      let best = items[0];
      for (let i = 1; i < items.length; i++) if (__py.gt(items[i], best)) best = items[i];
      return best;
    },
    any(iterable) { for (const x of __py.iter(iterable)) if (__py.bool(x)) return true; return false; },
    all(iterable) { for (const x of __py.iter(iterable)) if (!__py.bool(x)) return false; return true; },
    abs(x) {
      if (isPyFloat(x)) return mkFloat(Math.abs(x.v));
      return typeof x === 'bigint' ? (x < 0n ? -x : x) : Math.abs(toNum(x));
    },
    round: bankerRound,
    divmod(a, b) { return makeTuple([__py.floordiv(a, b), __py.mod(a, b)]); },
    int(x, base) {
      if (x === undefined) return 0;
      if (x instanceof PyFloat) return Math.trunc(x.v);
      if (typeof x === 'string') {
        const s = x.trim();
        if (base !== undefined) {
          const n = parseInt(s, toNum(base));
          if (Number.isNaN(n)) throw new PyError('ValueError', "invalid literal for int(): '" + x + "'");
          return n;
        }
        if (/^[+-]?\d+$/.test(s)) {
          const b = BigInt(s);
          return maybeDemoteBig(b);
        }
        throw new PyError('ValueError', "invalid literal for int() with base 10: '" + x + "'");
      }
      if (typeof x === 'bigint') return maybeDemoteBig(x);
      if (typeof x === 'boolean') return x ? 1 : 0;
      if (typeof x === 'number') return Math.trunc(x);
      throw new PyError('TypeError', 'int() argument must be a string or a number');
    },
    float(x) {
      if (x === undefined) return mkFloat(0.0);
      if (x instanceof PyFloat) return x;
      const n = typeof x === 'bigint' ? Number(x) : (typeof x === 'boolean' ? (x ? 1.0 : 0.0) : Number(x));
      if (Number.isNaN(n) && String(x).trim().toLowerCase() !== 'nan') {
        throw new PyError('ValueError', "could not convert string to float: '" + x + "'");
      }
      return mkFloat(n);
    },
    type(x) {
      if (typeof x === 'boolean') return __py.bool;
      if (isIntVal(x)) return __py.int;
      if (isPyFloat(x)) return __py.float;
      if (typeof x === 'string') return __py.str;
      if (x instanceof PyTuple) return __py.tuple;
      if (__ArrayIsArray(x)) return __py.list;
      if (x instanceof PyDict) return __py.dict;
      if (x instanceof PySet) return __py.set;
      if (x && x.constructor && x.constructor.__pyFactory) return x.constructor.__pyFactory;
      if (x && x.pyType && __excMap[x.pyType]) return __excMap[x.pyType];
      return x === null || x === undefined ? null : Object;
    },
    issubclass(sub, bases) {
      if (__ArrayIsArray(bases)) return bases.some((b) => __py.issubclass(sub, b));
      if (sub === bases) return true;
      if (sub === __py.bool && bases === __py.int) return true;
      const sc = sub && sub.__cls ? sub.__cls : sub;
      const bc = bases && bases.__cls ? bases.__cls : bases;
      if (typeof sc === 'function' && typeof bc === 'function') {
        return sc === bc || sc.prototype instanceof bc;
      }
      return false;
    },
    getattr(obj, name) {
      if (name === 'constructor' || name === '__proto__' || name === 'prototype') {
        throw new PyError('AttributeError', "access to attribute '" + name + "' is restricted in the ZestSSH sandbox");
      }
      if (obj === null || obj === undefined) {
        throw new PyError('AttributeError', "'NoneType' object has no attribute '" + name + "'");
      }
      return obj[name];
    },
    ord(s) {
      const cps = Array.from(String(s));
      if (cps.length !== 1) throw new PyError('TypeError', 'ord() expected a character');
      return cps[0].codePointAt(0);
    },
    chr(n) { return String.fromCodePoint(toNum(n)); },
    hex(n) {
      const v = toBig(n);
      return v < 0n ? '-0x' + (-v).toString(16) : '0x' + v.toString(16);
    },
    bin(n) {
      const v = toBig(n);
      return v < 0n ? '-0b' + (-v).toString(2) : '0b' + v.toString(2);
    },
    oct(n) {
      const v = toBig(n);
      return v < 0n ? '-0o' + (-v).toString(8) : '0o' + v.toString(8);
    },
    isinstance(obj, cls) {
      if (__ArrayIsArray(cls)) return cls.some((c) => __py.isinstance(obj, c));
      if (cls === __py.int) return isIntVal(obj);
      if (cls === __py.float) return isPyFloat(obj);
      if (cls === __py.str) return typeof obj === 'string';
      if (cls === __py.bool) return typeof obj === 'boolean';
      if (cls === __py.list) return __ArrayIsArray(obj) && !(obj instanceof PyTuple);
      if (cls === __py.tuple) return obj instanceof PyTuple;
      if (cls === __py.dict) return obj instanceof PyDict;
      if (cls === __py.set) return obj instanceof PySet;
      if (cls && cls.__cls) return obj instanceof cls.__cls;
      if (typeof cls === 'function') return obj instanceof cls;
      return false;
    },
    open(path, mode) {
      const m = (mode === undefined || mode === null) ? 'r' : String(mode);
      const isRead = m.includes('r') && !m.includes('+') && !m.includes('w') && !m.includes('a');
      const isAppend = m.includes('a');
      const isWrite = m.includes('w');
      let closed = false;
      let content = isRead ? __callHost('fso.readText', { path: String(path) }) : '';
      let lines = content.length === 0 ? [] : content.replace(/\r\n/g, '\n').match(/[^\n]*\n|[^\n]+/g) || [];
      let lineIdx = 0;
      let outBuf = '';
      if (isWrite) {
        __callHost('fso.writeText', { path: String(path), text: '', append: false, createParents: false });
      }
      const handle = {
        read() {
          if (closed) throw new PyError('ValueError', 'I/O operation on closed file.');
          if (!isRead) throw new PyError('UnsupportedOperation', 'not readable');
          const rest = lines.slice(lineIdx).join('');
          lineIdx = lines.length;
          return rest;
        },
        readline() {
          if (closed) throw new PyError('ValueError', 'I/O operation on closed file.');
          return lineIdx < lines.length ? lines[lineIdx++] : '';
        },
        readlines() {
          if (closed) throw new PyError('ValueError', 'I/O operation on closed file.');
          const rest = lines.slice(lineIdx);
          lineIdx = lines.length;
          return rest;
        },
        write(text) {
          if (closed) throw new PyError('ValueError', 'I/O operation on closed file.');
          if (isRead) throw new PyError('UnsupportedOperation', 'not writable');
          const s = String(text);
          outBuf += s;
          return s.length;
        },
        writelines(list) {
          for (const s of __py.iter(list)) this.write(s);
        },
        close() {
          if (closed) return;
          closed = true;
          if (!isRead && outBuf.length > 0) {
            __callHost('fso.writeText', { path: String(path), text: outBuf, append: isAppend, createParents: false });
            outBuf = '';
          }
        },
        __enter__() { return handle; },
        __exit__() { handle.close(); return false; },
        [Symbol.iterator]() { return lines.slice(lineIdx)[Symbol.iterator](); },
      };
      return handle;
    },

    importModule(name) {
      const mod = __pyModules[name];
      if (!mod) {
        throw new PyError('ImportError', "Module '" + name + "' is not available in the ZestSSH Python sandbox.");
      }
      return mod;
    },
  };

  function __pyStrMethod(s, name, args, kwargs) {
    switch (name) {
      case 'strip': {
        if (!args.length) return s.trim();
        const chars = String(args[0]).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        return s.replace(new RegExp('^[' + chars + ']+|[' + chars + ']+$', 'g'), '');
      }
      case 'lstrip': {
        if (!args.length) return s.trimStart();
        const chars = String(args[0]).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        return s.replace(new RegExp('^[' + chars + ']+', 'g'), '');
      }
      case 'rstrip': {
        if (!args.length) return s.trimEnd();
        const chars = String(args[0]).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        return s.replace(new RegExp('[' + chars + ']+$', 'g'), '');
      }
      case 'lower': return s.toLowerCase();
      case 'upper': return s.toUpperCase();
      case 'capitalize': return s.length ? s[0].toUpperCase() + s.slice(1).toLowerCase() : '';
      case 'title': return s.replace(/\w\S*/g, (w) => w[0].toUpperCase() + w.slice(1).toLowerCase());
      case 'startswith': {
        const prefix = args[0];
        if (prefix instanceof PyTuple) return prefix.some((p) => s.startsWith(String(p)));
        return s.startsWith(String(prefix));
      }
      case 'endswith': {
        const suffix = args[0];
        if (suffix instanceof PyTuple) return suffix.some((p) => s.endsWith(String(p)));
        return s.endsWith(String(suffix));
      }
      case 'split': {
        const sep = args.length > 0 ? args[0] : null;
        const maxsplit = args.length > 1 ? toNum(args[1]) : -1;
        if (sep === null || sep === undefined) {
          const trimmed = s.trim();
          if (!trimmed) return [];
          const parts = trimmed.split(/\s+/);
          if (maxsplit >= 0 && parts.length > maxsplit + 1) {
            // Re-split preserving remainder
            const out = [];
            let cur = trimmed;
            for (let i = 0; i < maxsplit; i++) {
              const m = /\s+/.exec(cur);
              if (!m) break;
              out.push(cur.slice(0, m.index));
              cur = cur.slice(m.index + m[0].length);
            }
            out.push(cur);
            return out;
          }
          return parts;
        }
        const sepStr = String(sep);
        if (maxsplit < 0) return s.split(sepStr);
        const out = [];
        let rest = s;
        for (let i = 0; i < maxsplit; i++) {
          const idx = rest.indexOf(sepStr);
          if (idx < 0) break;
          out.push(rest.slice(0, idx));
          rest = rest.slice(idx + sepStr.length);
        }
        out.push(rest);
        return out;
      }
      case 'splitlines': {
        const keepends = args.length > 0 ? !!args[0] : false;
        if (!s) return [];
        const matches = s.match(/[^\r\n]*(?:\r\n|\r|\n)?/g) || [];
        const out = [];
        for (const m of matches) {
          if (m === '') continue;
          out.push(keepends ? m : m.replace(/(?:\r\n|\r|\n)$/, ''));
        }
        return out;
      }
      case 'join': {
        const parts = [];
        for (const x of __py.iter(args[0])) parts.push(String(x));
        return parts.join(s);
      }
      case 'replace': {
        const oldStr = String(args[0]);
        const newStr = String(args[1]);
        const count = args.length > 2 ? toNum(args[2]) : -1;
        if (count < 0) return s.split(oldStr).join(newStr);
        let out = s;
        for (let i = 0; i < count; i++) {
          const idx = out.indexOf(oldStr);
          if (idx < 0) break;
          out = out.slice(0, idx) + newStr + out.slice(idx + oldStr.length);
        }
        return out;
      }
      case 'find': return s.indexOf(String(args[0]), args.length > 1 ? toNum(args[1]) : 0);
      case 'rfind': return s.lastIndexOf(String(args[0]));
      case 'index': {
        const i = s.indexOf(String(args[0]), args.length > 1 ? toNum(args[1]) : 0);
        if (i < 0) throw new PyError('ValueError', 'substring not found');
        return i;
      }
      case 'count': {
        const sub = String(args[0]);
        if (!sub) return s.length + 1;
        let c = 0, pos = 0;
        while ((pos = s.indexOf(sub, pos)) >= 0) { c++; pos += sub.length; }
        return c;
      }
      case 'isdigit': return s.length > 0 && /^[0-9]+$/.test(s);
      case 'isalpha': return s.length > 0 && /^[A-Za-z]+$/.test(s);
      case 'isalnum': return s.length > 0 && /^[A-Za-z0-9]+$/.test(s);
      case 'isspace': return s.length > 0 && /^\s+$/.test(s);
      case 'zfill': {
        const w = toNum(args[0]);
        if (s.startsWith('-') || s.startsWith('+')) return s[0] + s.slice(1).padStart(w - 1, '0');
        return s.padStart(w, '0');
      }
      case 'ljust': return s.padEnd(toNum(args[0]), args.length > 1 ? String(args[1]) : ' ');
      case 'rjust': return s.padStart(toNum(args[0]), args.length > 1 ? String(args[1]) : ' ');
      case 'format': {
        let autoIdx = 0;
        return s.replace(/\{\{|\}\}|\{([^}:]*)(?::([^}]*))?\}/g, (match, field, spec) => {
          if (match === '{{') return '{';
          if (match === '}}') return '}';
          let val;
          if (field === '') val = args[autoIdx++];
          else if (/^\d+$/.test(field)) val = args[Number(field)];
          else if (kwargs && Object.prototype.hasOwnProperty.call(kwargs, field)) val = kwargs[field];
          else throw new PyError('KeyError', field);
          return formatSpec(val, spec);
        });
      }
      default:
        throw new PyError('AttributeError', "'str' object has no attribute '" + name + "'");
    }
  }

  function __pyListMethod(arr, name, args, kwargs) {
    switch (name) {
      case 'append': arr.push(args[0]); return null;
      case 'extend': for (const x of __py.iter(args[0])) arr.push(x); return null;
      case 'insert': arr.splice(toNum(args[0]), 0, args[1]); return null;
      case 'pop': {
        if (arr.length === 0) throw new PyError('IndexError', 'pop from empty list');
        if (!args.length) return arr.pop();
        let i = toNum(args[0]);
        if (i < 0) i += arr.length;
        if (i < 0 || i >= arr.length) throw new PyError('IndexError', 'pop index out of range');
        return arr.splice(i, 1)[0];
      }
      case 'remove': {
        const i = arr.findIndex((x) => __py.eq(x, args[0]));
        if (i < 0) throw new PyError('ValueError', 'list.remove(x): x not in list');
        arr.splice(i, 1);
        return null;
      }
      case 'clear': arr.length = 0; return null;
      case 'copy': return arr.slice();
      case 'reverse': arr.reverse(); return null;
      case 'count': return arr.filter((x) => __py.eq(x, args[0])).length;
      case 'index': {
        const i = arr.findIndex((x) => __py.eq(x, args[0]));
        if (i < 0) throw new PyError('ValueError', 'x is not in list');
        return i;
      }
      case 'sort': {
        const keyFn = kwargs && kwargs.key ? kwargs.key : null;
        const rev = kwargs && kwargs.reverse ? true : false;
        arr.sort((a, b) => {
          const c = __py.cmp(keyFn ? keyFn(a) : a, keyFn ? keyFn(b) : b);
          return rev ? -c : c;
        });
        return null;
      }
      default:
        throw new PyError('AttributeError', "'list' object has no attribute '" + name + "'");
    }
  }

  // ---- Allowlisted stdlib modules ----
  function makeRegexFlags(flags) {
    const f = flags ? toNum(flags) : 0;
    let out = '';
    if (f & 2) out += 'i';
    if (f & 8) out += 'm';
    if (f & 16) out += 's';
    return out;
  }
  function wrapMatch(m) {
    if (!m) return null;
    return {
      group(i) {
        const idx = i === undefined ? 0 : i;
        if (typeof idx === 'string') return (m.groups && m.groups[idx] !== undefined) ? m.groups[idx] : null;
        return m[idx] === undefined ? null : m[idx];
      },
      groups(defVal) {
        const d = defVal === undefined ? null : defVal;
        return makeTuple(m.slice(1).map((x) => (x === undefined ? d : x)));
      },
      groupdict() { return new PyDict(m.groups || {}); },
      start() { return m.index; },
      end() { return m.index + m[0].length; },
      span() { return makeTuple([m.index, m.index + m[0].length]); },
    };
  }
  function pyToJsRegex(pattern) {
    // Convert Python (?P<name>...) named groups to JS (?<name>...)
    return String(pattern).replace(/\(\?P<([A-Za-z_]\w*)>/g, '(?<$1>');
  }

  const reModule = {
    IGNORECASE: 2, I: 2, MULTILINE: 8, M: 8, DOTALL: 16, S: 16,
    search(pattern, text, flags) {
      const re = new RegExp(pyToJsRegex(pattern), makeRegexFlags(flags));
      return wrapMatch(re.exec(String(text)));
    },
    match(pattern, text, flags) {
      const re = new RegExp('^(?:' + pyToJsRegex(pattern) + ')', makeRegexFlags(flags));
      return wrapMatch(re.exec(String(text)));
    },
    fullmatch(pattern, text, flags) {
      const re = new RegExp('^(?:' + pyToJsRegex(pattern) + ')$', makeRegexFlags(flags));
      return wrapMatch(re.exec(String(text)));
    },
    findall(pattern, text, flags) {
      const re = new RegExp(pyToJsRegex(pattern), makeRegexFlags(flags) + 'g');
      const out = [];
      let m;
      const str = String(text);
      while ((m = re.exec(str)) !== null) {
        if (m.length === 1) out.push(m[0]);
        else if (m.length === 2) out.push(m[1] === undefined ? '' : m[1]);
        else out.push(makeTuple(m.slice(1).map((x) => (x === undefined ? '' : x))));
        if (m[0].length === 0) re.lastIndex++;
      }
      return out;
    },
    sub(pattern, repl, text, count, flags) {
      const lim = count ? toNum(count) : 0;
      const re = new RegExp(pyToJsRegex(pattern), makeRegexFlags(flags) + 'g');
      let replaced = 0;
      return String(text).replace(re, (...args) => {
        if (lim > 0 && replaced >= lim) return args[0];
        replaced++;
        if (typeof repl === 'function') {
          return String(repl(wrapMatch(args)));
        }
        return String(repl).replace(/\\(\d+)/g, (_, g) => args[Number(g)] || '');
      });
    },
    split(pattern, text, maxsplit, flags) {
      const re = new RegExp(pyToJsRegex(pattern), makeRegexFlags(flags));
      return String(text).split(re);
    },
    compile(pattern, flags) {
      return {
        search: (t) => reModule.search(pattern, t, flags),
        match: (t) => reModule.match(pattern, t, flags),
        fullmatch: (t) => reModule.fullmatch(pattern, t, flags),
        findall: (t) => reModule.findall(pattern, t, flags),
        sub: (r, t, c) => reModule.sub(pattern, r, t, c, flags),
        split: (t, m) => reModule.split(pattern, t, m, flags),
      };
    },
  };

  const jsonModule = {
    loads(s) {
      const raw = JSON.parse(String(s));
      function convert(v) {
        if (v === null || typeof v !== 'object') return v;
        if (__ArrayIsArray(v)) return v.map(convert);
        const d = new PyDict();
        for (const k of Object.keys(v)) d.set(k, convert(v[k]));
        return d;
      }
      return convert(raw);
    },
    dumps(obj, kw) {
      function plain(v) {
        if (v === null || v === undefined) return null;
        if (typeof v === 'bigint') return Number(v);
        if (v instanceof PyDict) {
          const o = {};
          for (const [k, val] of v.__map.values()) o[String(k)] = plain(val);
          return o;
        }
        if (__ArrayIsArray(v)) return v.map(plain);
        return v;
      }
      const indent = kw && kw.indent ? toNum(kw.indent) : undefined;
      return JSON.stringify(plain(obj), null, indent);
    },
  };

  const mathModule = {
    pi: Math.PI, e: Math.E, inf: Infinity, nan: NaN,
    floor: (x) => Math.floor(toNum(x)),
    ceil: (x) => Math.ceil(toNum(x)),
    trunc: (x) => Math.trunc(toNum(x)),
    sqrt: (x) => Math.sqrt(toNum(x)),
    pow: (x, y) => Math.pow(toNum(x), toNum(y)),
    fabs: (x) => Math.abs(toNum(x)),
    log: (x, base) => base === undefined ? Math.log(toNum(x)) : Math.log(toNum(x)) / Math.log(toNum(base)),
    log10: (x) => Math.log10(toNum(x)),
    sin: (x) => Math.sin(toNum(x)),
    cos: (x) => Math.cos(toNum(x)),
    tan: (x) => Math.tan(toNum(x)),
    isnan: (x) => Number.isNaN(toNum(x)),
    isinf: (x) => !Number.isFinite(toNum(x)) && !Number.isNaN(toNum(x)),
    gcd(a, b) {
      let x = toBig(a); if (x < 0n) x = -x;
      let y = toBig(b); if (y < 0n) y = -y;
      while (y !== 0n) { const t = x % y; x = y; y = t; }
      return maybeDemoteBig(x);
    },
  };

  const timeModule = {
    sleep(sec) {
      const ms = Math.max(0, Math.floor(toNum(sec) * 1000));
      __callHost('crt.sleep', { ms });
      return null;
    },
    time: () => Date.now() / 1000,
    monotonic: () => Date.now() / 1000,
  };

  const osPathModule = {
    join(...parts) {
      return parts.map(String).filter((p) => p.length > 0).join('/').replace(/\/+/g, '/');
    },
    basename(p) {
      const parts = String(p).replace(/\\/g, '/').split('/');
      return parts[parts.length - 1] || '';
    },
    dirname(p) {
      const norm = String(p).replace(/\\/g, '/').replace(/\/+$/, '');
      const idx = norm.lastIndexOf('/');
      return idx < 0 ? '' : (idx === 0 ? '/' : norm.slice(0, idx));
    },
    splitext(p) {
      const s = String(p);
      const slash = Math.max(s.lastIndexOf('/'), s.lastIndexOf('\\'));
      const dot = s.lastIndexOf('.');
      if (dot > slash + 1) return makeTuple([s.slice(0, dot), s.slice(dot)]);
      return makeTuple([s, '']);
    },
    exists(p) {
      return !!__callHost('fso.fileExists', { path: String(p) }) || !!__callHost('fso.folderExists', { path: String(p) });
    },
    isfile(p) { return !!__callHost('fso.fileExists', { path: String(p) }); },
    isdir(p) { return !!__callHost('fso.folderExists', { path: String(p) }); },
  };

  const osModule = {
    path: osPathModule,
    sep: '/',
    linesep: '\n',
    environ: new PyDict(),
    getcwd() { return '/'; },
    listdir(p) { return __callHost('fso.listDirectory', { path: p === undefined ? '' : String(p) }); },
    makedirs(p) { __callHost('fso.createFolder', { path: String(p) }); return null; },
    remove(p) { __callHost('fso.deleteFile', { path: String(p) }); return null; },
    unlink(p) { __callHost('fso.deleteFile', { path: String(p) }); return null; },
  };

  function parseCsvRow(line, delim) {
    const out = [];
    let cur = '';
    let inQ = false;
    for (let i = 0; i < line.length; i++) {
      const c = line[i];
      if (inQ) {
        if (c === '"' && line[i + 1] === '"') { cur += '"'; i++; }
        else if (c === '"') { inQ = false; }
        else cur += c;
      } else {
        if (c === '"') inQ = true;
        else if (c === delim) { out.push(cur); cur = ''; }
        else cur += c;
      }
    }
    out.push(cur);
    return out;
  }

  const csvModule = {
    reader(lines, kw) {
      const delim = kw && kw.delimiter ? String(kw.delimiter) : ',';
      const out = [];
      for (const raw of __py.iter(lines)) {
        const s = String(raw).replace(/\r?\n$/, '');
        if (s.length === 0) continue;
        out.push(parseCsvRow(s, delim));
      }
      return out;
    },
    writer(fileObj, kw) {
      const delim = kw && kw.delimiter ? String(kw.delimiter) : ',';
      function esc(cell) {
        const s = __py.str(cell);
        if (s.includes(delim) || s.includes('"') || s.includes('\n')) {
          return '"' + s.replace(/"/g, '""') + '"';
        }
        return s;
      }
      return {
        writerow(row) {
          const line = Array.from(__py.iter(row), esc).join(delim) + '\n';
          fileObj.write(line);
        },
        writerows(rows) { for (const r of __py.iter(rows)) this.writerow(r); },
      };
    },
  };

  function pad2(n) { return String(n).padStart(2, '0'); }
  function formatDt(d, fmt) {
    return String(fmt)
      .replace(/%Y/g, String(d.getFullYear()))
      .replace(/%m/g, pad2(d.getMonth() + 1))
      .replace(/%d/g, pad2(d.getDate()))
      .replace(/%H/g, pad2(d.getHours()))
      .replace(/%M/g, pad2(d.getMinutes()))
      .replace(/%S/g, pad2(d.getSeconds()));
  }
  function wrapDate(d) {
    return {
      year: d.getFullYear(), month: d.getMonth() + 1, day: d.getDate(),
      hour: d.getHours(), minute: d.getMinutes(), second: d.getSeconds(),
      strftime: (fmt) => formatDt(d, fmt),
      isoformat: () => d.toISOString(),
    };
  }
  const datetimeModule = {
    datetime: {
      now: () => wrapDate(new Date()),
      utcnow: () => wrapDate(new Date()),
    },
  };

  const sysModule = {
    argv: (() => {
      const list = ['script.py'];
      if (typeof crt !== 'undefined' && crt.Arguments) {
        for (let i = 0; i < crt.Arguments.Count; i++) list.push(crt.Arguments.GetArg(i));
      }
      return list;
    })(),
    version: '3.12 (ZestSSH sandbox)',
    platform: 'zestssh',
    exit(code) {
      const c = code === undefined || code === null ? 0 : toNum(code);
      if (c === 0 && typeof crt !== 'undefined' && crt.Quit) {
        crt.Quit();
      }
      throw SystemExit(code === undefined ? 0 : code);
    },
  };

  const stringModule = {
    ascii_lowercase: 'abcdefghijklmnopqrstuvwxyz',
    ascii_uppercase: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ',
    ascii_letters: 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ',
    digits: '0123456789',
    hexdigits: '0123456789abcdefABCDEF',
    whitespace: ' \t\n\r\x0b\x0c',
  };

  const __pyModules = {
    re: reModule,
    json: jsonModule,
    math: mathModule,
    time: timeModule,
    os: osModule,
    'os.path': osPathModule,
    csv: csvModule,
    datetime: datetimeModule,
    sys: sysModule,
    string: stringModule,
  };

  globalThis.__py = __py;
  globalThis.None = null;
  globalThis.True = true;
  globalThis.False = false;
})();
''';
