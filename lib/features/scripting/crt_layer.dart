import 'package:zestssh/features/scripting/script_api.dart';

/// All host-side calls used by the unified SecureCRT `crt` compatibility layer (A4)
/// and the JScript `Scripting.FileSystemObject` layer (A5).
///
/// Every call is validated through [ScriptRunner] using the same [checkScriptArguments]
/// gate as `zest.*` calls.
const List<ScriptCall> kCrtCompatCalls = [
  // ---- crt.Screen ----
  ScriptCall(
    name: 'crt.screen.send',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('text', ScriptParamType.string, 'Text to send to the session.', maxLength: kScriptTypedMax),
    ],
    returns: 'null',
    about: 'Sends text to the attached SecureCRT-compatible session.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'crt.screen.sendSpecial',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('name', ScriptParamType.string, 'SecureCRT special key name (e.g. VT_CURSOR_UP).', maxLength: 64),
    ],
    returns: 'null',
    about: 'Sends a SecureCRT special key sequence to the session.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'crt.screen.waitForString',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('text', ScriptParamType.string, 'Literal text to wait for.', maxLength: 4096),
      ScriptParam('timeoutMs', ScriptParamType.integer, 'Per-call timeout in ms (0 means no per-call timeout).',
          required: false, positional: false, min: 0, max: 3600000),
      ScriptParam('ignoreCase', ScriptParamType.boolean, 'Whether to ignore ASCII case.', required: false, positional: false),
      ScriptParam('synchronous', ScriptParamType.boolean, 'Whether to scan buffered unread output.',
          required: false, positional: false),
      ScriptParam('ignoreEscape', ScriptParamType.boolean, 'Whether to strip ANSI escape sequences while scanning.',
          required: false, positional: false),
    ],
    returns: '{ matched: boolean, timedOut: boolean }',
    about: 'Waits for a literal string on the session screen; returns false on per-call timeout.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.waitForStrings',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('patternsJson', ScriptParamType.string, 'JSON array of literal strings to wait for.', maxLength: 65536),
      ScriptParam('timeoutMs', ScriptParamType.integer, 'Per-call timeout in ms (0 means no per-call timeout).',
          required: false, positional: false, min: 0, max: 3600000),
      ScriptParam('ignoreCase', ScriptParamType.boolean, 'Whether to ignore ASCII case.', required: false, positional: false),
      ScriptParam('synchronous', ScriptParamType.boolean, 'Whether to scan buffered unread output.',
          required: false, positional: false),
      ScriptParam('ignoreEscape', ScriptParamType.boolean, 'Whether to strip ANSI escape sequences while scanning.',
          required: false, positional: false),
    ],
    returns: '{ index: number, match: string, timedOut: boolean }',
    about: 'Waits for any of several literal strings; returns 1-based index or 0 on timeout.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.readString',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('patternsJson', ScriptParamType.string, 'JSON array of terminator strings.', maxLength: 65536),
      ScriptParam('timeoutMs', ScriptParamType.integer, 'Per-call timeout in ms (0 means no per-call timeout).',
          required: false, positional: false, min: 0, max: 3600000),
      ScriptParam('ignoreCase', ScriptParamType.boolean, 'Whether to ignore ASCII case.', required: false, positional: false),
      ScriptParam('synchronous', ScriptParamType.boolean, 'Whether to scan buffered unread output.',
          required: false, positional: false),
      ScriptParam('ignoreEscape', ScriptParamType.boolean, 'Whether to strip ANSI escape sequences while scanning.',
          required: false, positional: false),
    ],
    returns: '{ text: string, matchIndex: number, timedOut: boolean }',
    about: 'Reads text received up to any terminator string; returns text before match and 1-based matchIndex.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.waitForCursor',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('timeoutMs', ScriptParamType.integer, 'Timeout in ms.', required: false, positional: false, min: 1, max: 3600000),
    ],
    returns: 'boolean',
    about: 'Waits for cursor movement (new output) up to timeoutMs.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.get',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('row1', ScriptParamType.integer, 'Top 1-based row.', min: 1, max: 500),
      ScriptParam('col1', ScriptParamType.integer, 'Left 1-based column (0 is the first too).', min: 0, max: 512),
      ScriptParam('row2', ScriptParamType.integer, 'Bottom 1-based row.', min: 1, max: 500),
      ScriptParam('col2', ScriptParamType.integer, 'Right 1-based column (0 is the first too).', min: 0, max: 512),
      ScriptParam('lineEnds', ScriptParamType.boolean, 'Put a carriage return and a line feed between the rows.',
          required: false, positional: false),
    ],
    returns: 'string',
    about: 'Reads a rectangular region from the session screen buffer.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.clear',
    kind: ScriptCallKind.sessionLayer,
    params: [],
    returns: 'null',
    about: 'Advances the read cursor past current screen output.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.screen.info',
    kind: ScriptCallKind.sessionLayer,
    params: [],
    returns: '{ rows, columns, currentRow, currentColumn }',
    about: 'Returns screen geometry and current cursor row/column.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),

  // ---- crt.Session ----
  ScriptCall(
    name: 'crt.session.connect',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('spec', ScriptParamType.string, 'SecureCRT connect string (/S name or /SSH2 host).', maxLength: 1024),
      ScriptParam('inTab', ScriptParamType.boolean, 'Whether to open as a separate tab session.',
          required: false, positional: false),
    ],
    returns: '{ session, hostname, port, username, connected, path }',
    about: 'Connects a SecureCRT-compatible session; refuses /ACCEPTHOSTKEYS and /PASSWORD.',
    readsOnly: false,
    sendsToServer: true,
    needsYes: true,
  ),
  ScriptCall(
    name: 'crt.session.disconnect',
    kind: ScriptCallKind.sessionLayer,
    params: [],
    returns: 'null',
    about: 'Disconnects the session.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.session.info',
    kind: ScriptCallKind.sessionLayer,
    params: [],
    returns: '{ connected, hostname, port, username, logging, logFileName, path, remoteAddress }',
    about: 'Returns session metadata.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.session.log',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('enable', ScriptParamType.boolean, 'Start or stop session logging.'),
      ScriptParam('append', ScriptParamType.boolean, 'Append to existing log file.', required: false, positional: false),
      ScriptParam('raw', ScriptParamType.boolean, 'Raw output mode.', required: false, positional: false),
    ],
    returns: 'boolean',
    about: 'Toggles session logging into a file inside the granted folder.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.session.setLogFileName',
    kind: ScriptCallKind.sessionLayer,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Log file path inside the granted folder.', maxLength: 1024),
    ],
    returns: 'string',
    about: 'Sets and validates the session log file path against ScriptFileGrant.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),

  // ---- crt.Dialog ----
  ScriptCall(
    name: 'crt.dialog.messageBox',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('message', ScriptParamType.string, 'Dialog message.', maxLength: 4096),
      ScriptParam('title', ScriptParamType.string, 'Dialog title.', required: false, positional: false, maxLength: 256),
      ScriptParam('buttons', ScriptParamType.integer, 'Button/icon flags.', required: false, positional: false, min: 0, max: 65535),
    ],
    returns: 'number',
    about: 'Displays a message box and returns the button result code.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.dialog.prompt',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('message', ScriptParamType.string, 'Prompt message.', maxLength: 4096),
      ScriptParam('title', ScriptParamType.string, 'Dialog title.', required: false, positional: false, maxLength: 256),
      ScriptParam('defaultValue', ScriptParamType.string, 'Default text.', required: false, positional: false, maxLength: 2048),
      ScriptParam('isPassword', ScriptParamType.boolean, 'Mask input and redact from logs.', required: false, positional: false),
    ],
    returns: 'string',
    about: 'Prompts the user for input; password prompts redact output from logs and echo.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.dialog.fileOpenDialog',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('title', ScriptParamType.string, 'Dialog title.', required: false, positional: false, maxLength: 256),
      ScriptParam('buttonLabel', ScriptParamType.string, 'Button label.', required: false, positional: false, maxLength: 128),
      ScriptParam('defaultFilename', ScriptParamType.string, 'Default filename.', required: false, positional: false, maxLength: 512),
      ScriptParam('filter', ScriptParamType.string, 'File filter.', required: false, positional: false, maxLength: 512),
    ],
    returns: 'string',
    about: 'Prompts the user to pick a file within the granted folder.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),

  // ---- crt.Clipboard / crt.Sleep / crt.Quit / crt.Arguments ----
  ScriptCall(
    name: 'crt.clipboard.get',
    kind: ScriptCallKind.function,
    params: [],
    returns: 'string',
    about: 'Reads clipboard text when clipboard access is enabled for the run.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.clipboard.set',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('text', ScriptParamType.string, 'Clipboard text to write.', maxLength: 1024 * 1024),
    ],
    returns: 'null',
    about: 'Writes clipboard text when clipboard access is enabled for the run.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.sleep',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('ms', ScriptParamType.integer, 'Milliseconds to sleep.', min: 0, max: 3600000),
    ],
    returns: 'null',
    about: 'Interruptible blocking sleep for crt.Sleep(ms).',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.quit',
    kind: ScriptCallKind.function,
    params: [],
    returns: 'null',
    about: 'Signals clean script termination (ends only the script, never ZestSSH).',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'crt.init',
    kind: ScriptCallKind.function,
    params: [],
    returns: '{ session, arguments, scriptFullName, version }',
    about: 'Returns initial tab/session id, script arguments, script path, and version string.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),

  // ---- Scoped file access for JScript Scripting.FileSystemObject (A5) & Python open() (A3) ----
  ScriptCall(
    name: 'fso.readText',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Path inside granted folder.', maxLength: 1024),
    ],
    returns: 'string',
    about: 'Reads UTF-8 text from a file inside the run ScriptFileGrant.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.writeText',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Path inside granted folder.', maxLength: 1024),
      ScriptParam('text', ScriptParamType.string, 'Text to write.', maxLength: 8 * 1024 * 1024),
      ScriptParam('append', ScriptParamType.boolean, 'Append mode.', required: false, positional: false),
      ScriptParam('createParents', ScriptParamType.boolean, 'Create missing parent folders inside grant.',
          required: false, positional: false),
    ],
    returns: 'number',
    about: 'Writes or appends UTF-8 text inside the run ScriptFileGrant.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.fileExists',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Path inside granted folder.', maxLength: 1024),
    ],
    returns: 'boolean',
    about: 'Checks whether a file exists inside the run ScriptFileGrant.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.folderExists',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Path inside granted folder.', maxLength: 1024),
    ],
    returns: 'boolean',
    about: 'Checks whether a folder exists inside the run ScriptFileGrant.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.createFolder',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Folder path inside granted folder.', maxLength: 1024),
    ],
    returns: 'null',
    about: 'Creates a folder inside the run ScriptFileGrant.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.deleteFile',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'File path inside granted folder.', maxLength: 1024),
    ],
    returns: 'null',
    about: 'Deletes a file inside the run ScriptFileGrant.',
    readsOnly: false,
    sendsToServer: false,
    needsYes: false,
  ),
  ScriptCall(
    name: 'fso.listDirectory',
    kind: ScriptCallKind.function,
    params: [
      ScriptParam('path', ScriptParamType.string, 'Folder path inside granted folder.', maxLength: 1024),
    ],
    returns: 'string[]',
    about: 'Lists entry names inside a folder within the run ScriptFileGrant.',
    readsOnly: true,
    sendsToServer: false,
    needsYes: false,
  ),
];

final Map<String, ScriptCall> kCrtCompatCallsByName = {
  for (final c in kCrtCompatCalls) c.name: c,
};

/// The calls whose answer only a person gives: the run's time limit stands still while one waits.
const kCrtDialogCalls = ['crt.dialog.messageBox', 'crt.dialog.prompt', 'crt.dialog.fileOpenDialog'];

/// What each key of `crt.Screen.SendSpecial(...)` types. They are editing keys, asked about as any sent
/// with `Send` are (kScriptEditingKeys).
const Map<String, String> _kSpecialKeys = {
  'VT_CURSOR_UP': '\x1b[A',
  'VT_CURSOR_DOWN': '\x1b[B',
  'VT_CURSOR_RIGHT': '\x1b[C',
  'VT_CURSOR_LEFT': '\x1b[D',
  'VT_HOME': '\x1b[H',
  'VT_END': '\x1b[F',
};

/// What `crt.Screen.SendSpecial([name])` types, the same for a dry run, its plan and a run. A name it does
/// not know, and a break signal, which is no key, are refused.
String crtSpecialKeyTyped(String name) {
  final key = name.trim().toUpperCase();
  final typed = _kSpecialKeys[key];
  if (typed != null) return typed;
  if (key == 'TN_BREAK' || key == 'SSH_BREAK') {
    throw ScriptCallError('not_supported', 'crt.Screen.SendSpecial("$key"): ZestSSH sends no break signal, and types '
        'nothing in its place. To send Ctrl+C, use crt.Screen.Send with character 3.');
  }
  throw ScriptCallError('not_supported', 'crt.Screen.SendSpecial("$key") is not supported.');
}

/// Generates the SecureCRT `crt` compatibility layer prelude (and optionally JScript's
/// `ActiveXObject` for `Scripting.FileSystemObject` and `Scripting.Dictionary`).
///
/// Runs inside the same prelude function that receives `(__zestCall, __zestCallSync)` so
/// `__zestCallSync` stays strictly encapsulated and unreachable from user script code.
String crtApiLayer({bool includeJScript = false}) {
  final buf = StringBuffer()..write(_kCrtLayerJs);
  if (includeJScript) {
    buf.write(_kJScriptCompatJs);
  }
  return buf.toString();
}

/// Sentinel error class thrown by `crt.Quit()` (and caught by our top-level wrapper if needed,
/// or recognized by `CrtScriptHost` as a clean script stop).
const _kCrtLayerJs = r'''
(function() {
  const __sync = __zestCallSync;
  const __callCrt = (name, args) => __sync(name, __stringify(args || {}));
  const __Proxy = Proxy;
  const __ArrayIsArray = Array.isArray;
  const __MathFloor = Math.floor;
  const __Number = Number;

  function __secToMs(timeoutSec) {
    if (timeoutSec === undefined || timeoutSec === null) return 0;
    const n = __Number(timeoutSec);
    if (!Number.isFinite(n) || n < 0) {
      throw __zestError('bad_argument', 'Timeout must be a non-negative number of seconds.');
    }
    if (n === 0) return 0;
    return __MathFloor(n * 1000);
  }

  // What is typed or waited for is text (or a number, written as one): a missing value, a list or an
  // object is refused, never typed as a word for itself.
  function __text(value, where) {
    if (typeof value === 'string') return value;
    if (typeof value === 'number' && Number.isFinite(value)) return __String(value);
    throw __zestError('bad_argument', where + ' takes text.');
  }
  const __words = (value, where) => (typeof value === 'boolean' ? __String(value) : __text(value, where));
  const __isNumber = (v) => typeof v === 'number' || (v !== null && typeof v === 'object' && !__ArrayIsArray(v) && typeof v.valueOf() === 'number');

  // What WaitForStrings and ReadString are given: a list of strings, or the strings one after the other,
  // then how many seconds to wait, then whether capitals are told apart.
  function __waitArguments(args, where) {
    let rest = Array.from(args);
    let patterns;
    if (__ArrayIsArray(rest[0])) {
      patterns = rest.shift();
    } else {
      let end = rest.length;
      if (end > 1 && typeof rest[end - 1] === 'boolean') end--;
      if (end > 1 && __isNumber(rest[end - 1])) end--;
      patterns = rest.slice(0, end);
      rest = rest.slice(end);
      if (rest.length === 1 && typeof rest[0] === 'boolean') rest.unshift(undefined);
    }
    if (patterns.length === 0) throw __zestError('bad_argument', where + ' needs at least one string to wait for.');
    if (rest.length > 2) throw __zestError('bad_argument', where + ' takes strings, a timeout in seconds and a true or false for case.');
    return { patterns: Array.from(patterns, (x) => __text(x, where)), timeoutSec: rest[0], ignoreCase: rest[1] };
  }

  function __guardProxy(obj, label) {
    return new __Proxy(obj, {
      get(target, prop, receiver) {
        if (typeof prop === 'symbol' || prop === 'then' || prop === 'toJSON' || prop === 'valueOf' || prop === 'toString') {
          return Reflect.get(target, prop, receiver);
        }
        if (prop in target) {
          return Reflect.get(target, prop, receiver);
        }
        throw __zestError('not_supported', label + '.' + __String(prop) + ' is not supported in ZestSSH 6.0.');
      },
      set(target, prop, value, receiver) {
        if (prop in target) {
          return Reflect.set(target, prop, value, receiver);
        }
        throw __zestError('not_supported', label + '.' + __String(prop) + ' is not supported in ZestSSH 6.0.');
      }
    });
  }

  class CrtQuitSignal extends __Error {
    constructor() {
      super('Script ended by crt.Quit().');
      this.name = 'CrtQuit';
    }
  }
  globalThis.__CrtQuitSignal = CrtQuitSignal;

  const __init = __callCrt('crt.init', {}) || {};
  const __tabs = [];

  function __makeTab(initialSessionId, tabIndex) {
    let __sessionId = initialSessionId || '';
    let __synchronous = false;
    let __ignoreCase = false;
    let __ignoreEscape = true;
    let __matchIndex = 0;
    let __logFileName = '';
    let __caption = '';

    function __requireSession(where) {
      if (!__sessionId) {
        throw __zestError('closed', where + ': no active session. Call crt.Session.Connect(...) first or run on an open tab.');
      }
      return __sessionId;
    }

    const __screenTarget = {
      get Synchronous() { return __synchronous; },
      set Synchronous(v) { __synchronous = !!v; },
      get IgnoreCase() { return __ignoreCase; },
      set IgnoreCase(v) { __ignoreCase = !!v; },
      get IgnoreEscape() { return __ignoreEscape; },
      set IgnoreEscape(v) { __ignoreEscape = !!v; },
      get MatchIndex() { return __matchIndex; },
      get Rows() { return (__callCrt('crt.screen.info', { session: __requireSession('crt.Screen.Rows') }) || {}).rows || 24; },
      get Columns() { return (__callCrt('crt.screen.info', { session: __requireSession('crt.Screen.Columns') }) || {}).columns || 80; },
      get CurrentRow() { return (__callCrt('crt.screen.info', { session: __requireSession('crt.Screen.CurrentRow') }) || {}).currentRow || 1; },
      get CurrentColumn() { return (__callCrt('crt.screen.info', { session: __requireSession('crt.Screen.CurrentColumn') }) || {}).currentColumn || 1; },

      Send(text) {
        const sid = __requireSession('crt.Screen.Send');
        __callCrt('crt.screen.send', { session: sid, text: __text(text, 'crt.Screen.Send') });
      },
      SendKeys(keys) {
        const sid = __requireSession('crt.Screen.SendKeys');
        // The named keys that type a character; every other of its notations (^c, %x, {F1}, ~) is refused, as
        // typing the notation itself would type something else.
        const translated = __text(keys, 'crt.Screen.SendKeys')
          .replace(/\{ENTER\}/gi, '\r')
          .replace(/\{TAB\}/gi, '\t')
          .replace(/\{ESC\}/gi, '\x1b')
          .replace(/\{(BS|BACKSPACE)\}/gi, '\x08');
        const left = /[\^%+~(){}]/.exec(translated);
        if (left) {
          throw __zestError('not_supported', 'crt.Screen.SendKeys: "' + left[0] + '" is a key notation that is not supported (only {ENTER}, {TAB}, {ESC} and {BS} are). Use crt.Screen.Send.');
        }
        __callCrt('crt.screen.send', { session: sid, text: translated });
      },
      SendSpecial(name) {
        const sid = __requireSession('crt.Screen.SendSpecial');
        __callCrt('crt.screen.sendSpecial', { session: sid, name: __String(name) });
      },
      WaitForString(text, timeoutSec, ignoreCase) {
        if (typeof timeoutSec === 'boolean' && ignoreCase === undefined) {
          ignoreCase = timeoutSec;
          timeoutSec = undefined;
        }
        const sid = __requireSession('crt.Screen.WaitForString');
        const res = __callCrt('crt.screen.waitForString', {
          session: sid,
          text: __text(text, 'crt.Screen.WaitForString'),
          timeoutMs: __secToMs(timeoutSec),
          ignoreCase: __ignoreCase || !!ignoreCase,
          synchronous: __synchronous,
          ignoreEscape: __ignoreEscape,
        });
        __matchIndex = res && res.matched ? 1 : 0;
        return !!(res && res.matched);
      },
      WaitForStrings() {
        const sid = __requireSession('crt.Screen.WaitForStrings');
        const wait = __waitArguments(arguments, 'crt.Screen.WaitForStrings');
        const res = __callCrt('crt.screen.waitForStrings', {
          session: sid,
          patternsJson: __stringify(wait.patterns),
          timeoutMs: __secToMs(wait.timeoutSec),
          ignoreCase: __ignoreCase || !!wait.ignoreCase,
          synchronous: __synchronous,
          ignoreEscape: __ignoreEscape,
        });
        const idx = (res && typeof res.index === 'number') ? res.index : 0;
        __matchIndex = idx;
        return idx;
      },
      ReadString() {
        const sid = __requireSession('crt.Screen.ReadString');
        const wait = __waitArguments(arguments, 'crt.Screen.ReadString');
        const res = __callCrt('crt.screen.readString', {
          session: sid,
          patternsJson: __stringify(wait.patterns),
          timeoutMs: __secToMs(wait.timeoutSec),
          ignoreCase: __ignoreCase || !!wait.ignoreCase,
          synchronous: __synchronous,
          ignoreEscape: __ignoreEscape,
        });
        __matchIndex = (res && typeof res.matchIndex === 'number') ? res.matchIndex : 0;
        return (res && typeof res.text === 'string') ? res.text : '';
      },
      WaitForCursor(timeoutSec) {
        const sid = __requireSession('crt.Screen.WaitForCursor');
        const ms = __secToMs(timeoutSec) || 5000;
        return !!__callCrt('crt.screen.waitForCursor', { session: sid, timeoutMs: ms });
      },
      Get(row1, col1, row2, col2) {
        const sid = __requireSession('crt.Screen.Get');
        return __callCrt('crt.screen.get', {
          session: sid,
          row1: __MathFloor(__Number(row1)),
          col1: __MathFloor(__Number(col1)),
          row2: __MathFloor(__Number(row2)),
          col2: __MathFloor(__Number(col2)),
        });
      },
      Get2(row1, col1, row2, col2) {
        const sid = __requireSession('crt.Screen.Get2');
        return __callCrt('crt.screen.get', {
          session: sid,
          row1: __MathFloor(__Number(row1)),
          col1: __MathFloor(__Number(col1)),
          row2: __MathFloor(__Number(row2)),
          col2: __MathFloor(__Number(col2)),
          lineEnds: true,
        });
      },
      Clear() {
        const sid = __requireSession('crt.Screen.Clear');
        __callCrt('crt.screen.clear', { session: sid });
      },
    };
    const __screen = __guardProxy(__screenTarget, 'crt.Screen');

    const __sessionTarget = {
      get Connected() {
        if (!__sessionId) return false;
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return !!(info && info.connected);
      },
      get RemoteAddress() {
        if (!__sessionId) return '';
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return (info && info.remoteAddress) || '';
      },
      get RemotePort() {
        if (!__sessionId) return 0;
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return (info && info.port) || 0;
      },
      get Username() {
        if (!__sessionId) return '';
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return (info && info.username) || '';
      },
      get Path() {
        if (!__sessionId) return '';
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return (info && info.path) || '';
      },
      get Logging() {
        if (!__sessionId) return false;
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return !!(info && info.logging);
      },
      get LogFileName() {
        if (!__sessionId) return __logFileName;
        const info = __callCrt('crt.session.info', { session: __sessionId });
        return (info && info.logFileName) || __logFileName;
      },
      set LogFileName(path) {
        const p = __String(path);
        const sid = __requireSession('crt.Session.LogFileName');
        __logFileName = __callCrt('crt.session.setLogFileName', { session: sid, path: p }) || p;
      },
      Connect(spec) {
        const res = __callCrt('crt.session.connect', { spec: __String(spec), inTab: false });
        __sessionId = res.session;
        __caption = res.hostname || '';
        return true;
      },
      ConnectInTab(spec) {
        const res = __callCrt('crt.session.connect', { spec: __String(spec), inTab: true });
        const newTab = __makeTab(res.session, __tabs.length + 1);
        __tabs.push(newTab);
        return newTab;
      },
      Disconnect() {
        if (!__sessionId) return;
        __callCrt('crt.session.disconnect', { session: __sessionId });
      },
      Log(enable, append, raw) {
        const sid = __requireSession('crt.Session.Log');
        return !!__callCrt('crt.session.log', {
          session: sid,
          enable: !!enable,
          append: !!append,
          raw: !!raw,
        });
      },
    };
    const __sessionObj = __guardProxy(__sessionTarget, 'crt.Session');

    const __tabTarget = {
      get Index() { return tabIndex; },
      get Caption() { return __caption; },
      set Caption(v) { __caption = __String(v); },
      get Screen() { return __screen; },
      get Session() { return __sessionObj; },
      Activate() {},
      Close() { __sessionObj.Disconnect(); },
    };
    return __guardProxy(__tabTarget, 'crt.Tab');
  }

  const __initialTab = __makeTab(__init.session || '', 1);
  __tabs.push(__initialTab);

  const __argsList = __ArrayIsArray(__init.arguments) ? __init.arguments.slice() : [];
  const __argumentsObj = __guardProxy({
    get Count() { return __argsList.length; },
    GetArg(i) {
      const idx = __MathFloor(__Number(i));
      if (idx < 0 || idx >= __argsList.length) {
        throw __zestError('bad_argument', 'crt.Arguments.GetArg: index ' + idx + ' out of range.');
      }
      return __argsList[idx];
    },
  }, 'crt.Arguments');

  const __dialogObj = __guardProxy({
    MessageBox(message, title, buttons) {
      return __callCrt('crt.dialog.messageBox', {
        message: __words(message, 'crt.Dialog.MessageBox'),
        title: title === undefined || title === null ? '' : __words(title, 'crt.Dialog.MessageBox'),
        buttons: buttons === undefined || buttons === null ? 0 : __MathFloor(__Number(buttons)),
      });
    },
    Prompt(message, title, defaultValue, isPassword) {
      return __callCrt('crt.dialog.prompt', {
        message: __words(message, 'crt.Dialog.Prompt'),
        title: title === undefined || title === null ? '' : __words(title, 'crt.Dialog.Prompt'),
        defaultValue: defaultValue === undefined || defaultValue === null ? '' : __words(defaultValue, 'crt.Dialog.Prompt'),
        isPassword: !!isPassword,
      });
    },
    FileOpenDialog(title, buttonLabel, defaultFilename, filter) {
      return __callCrt('crt.dialog.fileOpenDialog', {
        title: title === undefined || title === null ? '' : __String(title),
        buttonLabel: buttonLabel === undefined || buttonLabel === null ? '' : __String(buttonLabel),
        defaultFilename: defaultFilename === undefined || defaultFilename === null ? '' : __String(defaultFilename),
        filter: filter === undefined || filter === null ? '' : __String(filter),
      });
    },
  }, 'crt.Dialog');

  const __clipboardObj = __guardProxy({
    get Format() { return 'CF_TEXT'; },
    get Text() { return __callCrt('crt.clipboard.get', {}) || ''; },
    set Text(v) { __callCrt('crt.clipboard.set', { text: __String(v) }); },
  }, 'crt.Clipboard');

  const __crtTarget = {
    get Version() { return __init.version || '6.0.0 (ZestSSH)'; },
    get ScriptFullName() { return __init.scriptFullName || ''; },
    get Arguments() { return __argumentsObj; },
    get Dialog() { return __dialogObj; },
    get Clipboard() { return __clipboardObj; },
    get Screen() { return __initialTab.Screen; },
    get Session() { return __initialTab.Session; },
    Sleep(ms) {
      const n = __MathFloor(__Number(ms));
      if (!Number.isFinite(n) || n < 0) {
        throw __zestError('bad_argument', 'crt.Sleep: ms must be a non-negative number.');
      }
      __callCrt('crt.sleep', { ms: n });
    },
    Quit() {
      __callCrt('crt.quit', {});
      throw new CrtQuitSignal();
    },
    GetScriptTab() { return __initialTab; },
    GetActiveTab() { return __tabs[__tabs.length - 1]; },
    GetTabCount() { return __tabs.length; },
    GetTab(index) {
      const i = __MathFloor(__Number(index));
      if (i < 1 || i > __tabs.length) {
        throw __zestError('bad_argument', 'crt.GetTab: 1-based index ' + i + ' out of range (1..' + __tabs.length + ').');
      }
      return __tabs[i - 1];
    },
  };

  globalThis.crt = __guardProxy(__crtTarget, 'crt');
})();
''';

/// JScript compatibility runtime (A5): scoped `Scripting.FileSystemObject` backed by
/// [ScriptFileGrant] and pure in-sandbox `Scripting.Dictionary`.
const _kJScriptCompatJs = r'''
(function() {
  const __sync = __zestCallSync;
  const __callFso = (name, args) => __sync(name, __stringify(args || {}));

  function __makeTextStream(path, mode, create) {
    // mode: 1 = ForReading, 2 = ForWriting, 8 = ForAppending
    const m = mode === undefined ? 1 : Number(mode);
    let closed = false;
    let lines = [];
    let cursor = 0;
    let writeBuf = '';

    if (m === 1) {
      const content = __callFso('fso.readText', { path: __String(path) });
      const normalized = content.replace(/\r\n/g, '\n');
      lines = normalized.length === 0 ? [] : normalized.split('\n');
      if (lines.length > 0 && lines[lines.length - 1] === '' && normalized.endsWith('\n')) {
        lines.pop();
      }
    } else if (m === 2) {
      // Truncate immediately (creates if allowed or overwrites).
      __callFso('fso.writeText', { path: __String(path), text: '', append: false, createParents: false });
    } else if (m === 8) {
      if (!create && !__callFso('fso.fileExists', { path: __String(path) })) {
        throw __zestError('not_found', 'File not found: ' + path);
      }
    } else {
      throw __zestError('bad_argument', 'Unsupported OpenTextFile mode: ' + m);
    }

    function ensureOpen() {
      if (closed) throw __zestError('closed', 'TextStream is already closed.');
    }

    return {
      get AtEndOfStream() {
        ensureOpen();
        return m === 1 ? cursor >= lines.length : true;
      },
      ReadAll() {
        ensureOpen();
        if (m !== 1) throw __zestError('bad_argument', 'TextStream is not open for reading.');
        const rest = lines.slice(cursor).join('\n');
        cursor = lines.length;
        return rest;
      },
      ReadLine() {
        ensureOpen();
        if (m !== 1) throw __zestError('bad_argument', 'TextStream is not open for reading.');
        if (cursor >= lines.length) return '';
        return lines[cursor++];
      },
      Write(text) {
        ensureOpen();
        if (m === 1) throw __zestError('bad_argument', 'TextStream is open for reading.');
        writeBuf += __String(text);
      },
      WriteLine(text) {
        ensureOpen();
        if (m === 1) throw __zestError('bad_argument', 'TextStream is open for reading.');
        writeBuf += (text === undefined ? '' : __String(text)) + '\n';
      },
      Close() {
        if (closed) return;
        closed = true;
        if ((m === 2 || m === 8) && writeBuf.length > 0) {
          __callFso('fso.writeText', {
            path: __String(path),
            text: writeBuf,
            append: m === 8,
            createParents: false,
          });
          writeBuf = '';
        }
      },
    };
  }

  function __makeFso() {
    return {
      OpenTextFile(path, iomode, create) {
        return __makeTextStream(path, iomode === undefined ? 1 : iomode, !!create);
      },
      CreateTextFile(path, overwrite) {
        if (overwrite === false && __callFso('fso.fileExists', { path: __String(path) })) {
          throw __zestError('already_exists', 'File already exists.');
        }
        return __makeTextStream(path, 2, true);
      },
      FileExists(path) {
        return !!__callFso('fso.fileExists', { path: __String(path) });
      },
      FolderExists(path) {
        return !!__callFso('fso.folderExists', { path: __String(path) });
      },
      CreateFolder(path) {
        __callFso('fso.createFolder', { path: __String(path) });
      },
      DeleteFile(path) {
        __callFso('fso.deleteFile', { path: __String(path) });
      },
      BuildPath(base, name) {
        const b = __String(base);
        const n = __String(name);
        if (!b) return n;
        if (!n) return b;
        return (b.endsWith('/') || b.endsWith('\\')) ? (b + n) : (b + '/' + n);
      },
      GetFileName(path) {
        const parts = __String(path).replace(/\\/g, '/').split('/');
        return parts[parts.length - 1] || '';
      },
      GetBaseName(path) {
        const fn = this.GetFileName(path);
        const dot = fn.lastIndexOf('.');
        return dot > 0 ? fn.slice(0, dot) : fn;
      },
      GetExtensionName(path) {
        const fn = this.GetFileName(path);
        const dot = fn.lastIndexOf('.');
        return dot > 0 ? fn.slice(dot + 1) : '';
      },
      GetParentFolderName(path) {
        const norm = __String(path).replace(/\\/g, '/').replace(/\/+$/, '');
        const idx = norm.lastIndexOf('/');
        return idx <= 0 ? '' : norm.slice(0, idx);
      },
    };
  }

  function __makeDictionary() {
    const entries = new Map();
    let compareMode = 0; // 0 = binary, 1 = text (case-insensitive)
    function normKey(k) {
      // A number and the text of it are two keys, as they are there.
      return compareMode === 1 && typeof k === 'string' ? k.toLowerCase() : k;
    }
    return {
      get CompareMode() { return compareMode; },
      set CompareMode(v) { compareMode = Number(v) ? 1 : 0; },
      get Count() { return entries.size; },
      Add(key, value) {
        const nk = normKey(key);
        if (entries.has(nk)) throw __zestError('bad_argument', 'Key already exists in Dictionary.');
        entries.set(nk, { k: key, v: value });
      },
      Exists(key) { return entries.has(normKey(key)); },
      Item(key) {
        const nk = normKey(key);
        // Reading a key that is not there adds it, with nothing in it, as there.
        if (!entries.has(nk)) entries.set(nk, { k: key, v: undefined });
        return entries.get(nk).v;
      },
      SetItem(key, value) {
        const nk = normKey(key);
        const e = entries.get(nk);
        if (e) e.v = value;
        else entries.set(nk, { k: key, v: value });
      },
      Keys() {
        const arr = Array.from(entries.values(), (e) => e.k);
        arr.toArray = () => arr.slice();
        return arr;
      },
      Items() {
        const arr = Array.from(entries.values(), (e) => e.v);
        arr.toArray = () => arr.slice();
        return arr;
      },
      Remove(key) {
        if (!entries.delete(normKey(key))) throw __zestError('bad_argument', 'Key is not in the Dictionary.');
      },
      RemoveAll() { entries.clear(); },
    };
  }

  globalThis.Enumerator = function Enumerator(collection) {
    let items = [];
    if (Array.isArray(collection)) {
      items = collection.slice();
    } else if (collection && typeof collection.toArray === 'function') {
      items = collection.toArray();
    } else if (collection && typeof collection.Keys === 'function') {
      items = collection.Keys().toArray();
    } else if (collection && typeof collection[Symbol.iterator] === 'function') {
      items = Array.from(collection);
    }
    let idx = 0;
    return {
      atEnd() { return idx >= items.length; },
      item() { return idx < items.length ? items[idx] : undefined; },
      moveFirst() { idx = 0; },
      moveNext() { if (idx < items.length) idx++; },
    };
  };

  globalThis.ActiveXObject = function ActiveXObject(progId) {
    const id = __String(progId).trim().toLowerCase();
    if (id === 'scripting.filesystemobject') return __makeFso();
    if (id === 'scripting.dictionary') return __makeDictionary();
    throw __zestError('not_supported', 'ActiveXObject("' + __String(progId) + '") is not supported in ZestSSH.');
  };
})();
''';

/// Parsed result of a SecureCRT `crt.Session.Connect(...)` specification.
class SecureCrtConnectSpec {
  const SecureCrtConnectSpec({
    this.savedSessionName,
    this.protocol,
    this.host,
    this.port,
    this.username,
    this.refusedReason,
  });

  final String? savedSessionName;
  final String? protocol;
  final String? host;
  final int? port;
  final String? username;

  /// Non-null when the spec contains a forbidden security flag (/ACCEPTHOSTKEYS, /PASSWORD).
  final String? refusedReason;

  bool get isRefused => refusedReason != null;
}

/// Parses a SecureCRT `Connect` / `ConnectInTab` command line, strictly refusing forbidden
/// security flags (`/ACCEPTHOSTKEYS*`, `/PASSWORD*`) and any unknown `/` switch across
/// all whitespace and quoted strings per A0/A4 security rules.
SecureCrtConnectSpec parseSecureCrtConnectSpec(String spec) {
  final tokens = _tokenizeConnectSpec(spec);
  SecureCrtConnectSpec refused(String why) => SecureCrtConnectSpec(refusedReason: 'crt.Session.Connect: $why');
  String? savedSession;
  String? protocol;
  String? username;
  int? port;
  String? host;

  const allowedNoArgSwitches = {'/T', '/N', '/NOMENU', '/SSH2', '/SSH1', '/TELNET', '/SERIAL'};
  const allowedValueSwitches = {'/S', '/L', '/P', '/PORT', '/TITLE', '/ICON', '/ARG'};

  bool isForbiddenHostKey(String upper) =>
      upper == '/ACCEPTHOSTKEYS' ||
      upper.startsWith('/ACCEPTHOSTKEYS=') ||
      upper.startsWith('/ACCEPTHOSTKEYS:');

  bool isForbiddenPassword(String upper) =>
      upper == '/PASSWORD' ||
      upper.startsWith('/PASSWORD=') ||
      upper.startsWith('/PASSWORD:') ||
      upper.startsWith('/P=') ||
      upper.startsWith('/P:');

  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    final upper = t.toUpperCase();
    // Also inspect words inside quoted tokens so "/PASSWORD hunter2" or "/ACCEPTHOSTKEYS=yes" cannot slip through.
    final innerWords = t.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    for (final w in innerWords) {
      final wu = w.toUpperCase();
      if (isForbiddenHostKey(wu)) {
        return const SecureCrtConnectSpec(
          refusedReason: '/ACCEPTHOSTKEYS is refused by ZestSSH for host-key security. Verify host keys in ZestSSH.',
        );
      }
      if (isForbiddenPassword(wu)) {
        return const SecureCrtConnectSpec(
          refusedReason: 'An inline /PASSWORD in Connect() is refused by ZestSSH. Use saved credentials or zest.secret().',
        );
      }
    }
    if (upper == '/S' && i + 1 < tokens.length) {
      savedSession = tokens[++i];
      continue;
    }
    if (upper == '/L' && i + 1 < tokens.length) {
      username = tokens[++i];
      continue;
    }
    if ((upper == '/PORT' || upper == '/P') && i + 1 < tokens.length) {
      port = int.tryParse(tokens[++i]);
      if (port == null || port < 1 || port > 65535) return refused('$t needs a port number.');
      continue;
    }
    if (upper == '/SSH1') return refused('SSH1 is not supported: use /SSH2.');
    if (upper == '/SSH2') {
      protocol = 'ssh';
      continue;
    }
    if (upper == '/TELNET') {
      protocol = 'telnet';
      continue;
    }
    if (upper == '/SERIAL') {
      protocol = 'serial';
      continue;
    }
    if (allowedValueSwitches.contains(upper)) {
      if (i + 1 >= tokens.length) return refused('$t needs a value after it.');
      i++;
      continue;
    }
    if (allowedNoArgSwitches.contains(upper)) {
      continue;
    }
    if (t.startsWith('/')) {
      return SecureCrtConnectSpec(
        refusedReason: 'Unsupported or unsafe switch "$t" in Connect() is refused by ZestSSH.',
      );
    }
    if (host != null) return refused('it names more than one host.');
    host = t;
  }

  return SecureCrtConnectSpec(
    savedSessionName: savedSession,
    protocol: protocol,
    host: host,
    port: port,
    username: username,
  );
}

List<String> _tokenizeConnectSpec(String spec) {
  final tokens = <String>[];
  final cur = StringBuffer();
  var inQuote = false;
  for (var i = 0; i < spec.length; i++) {
    final ch = spec[i];
    if (ch == '"') {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote && (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n')) {
      if (cur.isNotEmpty) {
        tokens.add(cur.toString());
        cur.clear();
      }
      continue;
    }
    cur.write(ch);
  }
  if (cur.isNotEmpty) tokens.add(cur.toString());
  return tokens;
}
