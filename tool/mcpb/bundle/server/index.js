#!/usr/bin/env node
// ZestSSH for Claude: a bridge between an AI app that starts MCP servers as programs (Claude
// Desktop's extensions, Claude's plugins) and the MCP server that runs inside the ZestSSH app on this
// computer.
//
// The AI app talks to this program over stdio (JSON-RPC, one message a line). This program sends
// each request on to ZestSSH at http://127.0.0.1:<port>/mcp with the person's token
// (Authorization: Bearer), and sends ZestSSH's answer back. It connects to nothing else: only
// 127.0.0.1, only ZestSSH's port. It keeps nothing on disk and writes no log but its own lines on
// stderr, which never hold the token.
//
// Before each request that carries the token, it asks the program on the port to prove it is
// ZestSSH (GET /mcp/proof with a random nonce, no token): ZestSSH answers with an HMAC-SHA-256 of
// the nonce and the address, keyed by the token's SHA-256, which ZestSSH keeps and nobody else has.
// Only where the answer matches is the token sent. Loopback ports are shared by every account of the
// computer: while ZestSSH is closed, a program of another account could listen on the port and would
// otherwise be handed the token. ZestSSH answers the proof from 5.0 on.
//
// Settings (environment):
//   ZESTSSH_TOKEN  this app's token from ZestSSH (Settings > AI apps > Add an AI app) (required)
//   ZESTSSH_PORT   the port ZestSSH shows there (default 47390)
//
// Toward ZestSSH it speaks MCP's 2026-07-28 revision, which has no session: every request names its
// revision and the AI app, so ZestSSH quitting and starting again between two requests changes
// nothing here. ZestSSH has served it since its MCP server came (4.1).
//
// While ZestSSH is not answering (not running, AI apps turned off, another port), the tools are
// still listed, from a copy of ZestSSH's own list (tools.json), and every call answers what to do.
// When ZestSSH answers again with a different list, the AI app is told to list the tools again.
//
// No dependencies: Node's own modules only.

'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const readline = require('node:readline');

const BRIDGE_NAME = 'zestssh';
const BRIDGE_VERSION = '1.0.0';
const DEFAULT_PORT = 47390;
const MCP_PATH = '/mcp';

/// Where ZestSSH proves it is ZestSSH, and what its proof is an HMAC of before the address and the
/// nonce (lib/features/mcp/mcp_server.dart says the same).
const PROOF_PATH = '/mcp/proof';
const PROOF_LABEL = 'zestssh-mcp-proof-1';

/// The revision spoken to ZestSSH.
const UPSTREAM_VERSION = '2026-07-28';

/// The revisions served to the AI app: the stateless one, and those that start with initialize.
const STATELESS_VERSION = '2026-07-28';
const HANDSHAKE_VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];

const META_VERSION = 'io.modelcontextprotocol/protocolVersion';
const META_CAPABILITIES = 'io.modelcontextprotocol/clientCapabilities';
const META_CLIENT_INFO = 'io.modelcontextprotocol/clientInfo';
const META_SERVER_INFO = 'io.modelcontextprotocol/serverInfo';

/// How long a request other than a tool call may take. A tool call waits for the person (a
/// question stays up 2 minutes; a script runs up to 5) and has no limit here: the AI app gives up
/// on it (notifications/cancelled), which this passes on.
const QUICK_TIMEOUT_MS = 5000;

/// While ZestSSH is not answering, how often to look again: from 2 s, doubling, up to 30 s.
const PROBE_FIRST_MS = 2000;
const PROBE_MAX_MS = 30000;

// ── Settings ─────────────────────────────────────────────────────────

/// A value the host left as its placeholder (a setting never filled in) counts as none.
function setting(name) {
  const v = (process.env[name] || '').trim();
  return /^\$\{[^}]*\}$/.test(v) ? '' : v;
}

/// The token as pasted: the whole `Authorization: Bearer ...` line or `Bearer ...` are taken too.
function cleanToken(raw) {
  return raw
    .replace(/^authorization\s*:\s*/i, '')
    .replace(/^bearer\s+/i, '')
    .trim();
}

function readConfig() {
  const token = cleanToken(setting('ZESTSSH_TOKEN'));
  const portText = setting('ZESTSSH_PORT');
  let port = DEFAULT_PORT;
  let problem = null;
  if (portText !== '') {
    const n = Number(portText);
    if (!Number.isInteger(n) || n < 1024 || n > 65535) {
      problem = `The port set for ZestSSH (${portText}) is not a port from 1024 to 65535. Set the port ZestSSH ` +
        'shows in Settings > AI apps (47390 unless it was changed there).';
    } else {
      port = n;
    }
  }
  if (problem === null && token === '') {
    problem = 'No ZestSSH token is set. In ZestSSH, open Settings > AI apps, turn on "Let AI apps use ZestSSH" ' +
      'and choose Add an AI app to get this app its own token, then paste it into the ZestSSH settings of this AI app (Claude Desktop: Settings > ' +
      'Extensions > ZestSSH > Configure). Nothing was sent to a host.';
  } else if (problem === null && !/^[\x21-\x7e]+$/.test(token)) {
    problem = 'The ZestSSH token set here has a space or a character a ZestSSH token never has. Copy it again ' +
      'from ZestSSH (Settings > AI apps) and paste it into the ZestSSH settings of this AI app. Nothing was sent ' +
      'to a host.';
  }
  return { token, port, problem };
}

const config = readConfig();

// ── The copy of ZestSSH's tool list ──────────────────────────────────

function readSnapshot() {
  try {
    const raw = JSON.parse(fs.readFileSync(path.join(__dirname, 'tools.json'), 'utf8'));
    return {
      instructions: typeof raw.instructions === 'string' ? raw.instructions : '',
      tools: Array.isArray(raw.tools) ? raw.tools : [],
    };
  } catch (e) {
    log(`tools.json could not be read (${e.code || e.name}); the tools show once ZestSSH answers`);
    return { instructions: '', tools: [] };
  }
}

// ── Logging (stderr only) ────────────────────────────────────────────

function log(text) {
  process.stderr.write(`[zestssh] ${text}\n`);
}

// ── What a failure tells the AI app ──────────────────────────────────

const NOTHING_SENT = 'Nothing was sent to a host.';

function failureText(failure) {
  const at = `127.0.0.1:${config.port}`;
  switch (failure.kind) {
    case 'config':
      return config.problem;
    case 'down':
      return `ZestSSH is not answering on this computer (${at}). Open ZestSSH and, in Settings > AI apps, turn on ` +
        '"Let AI apps use ZestSSH" (it needs ZestSSH Squeezed, on Windows, macOS or Linux). If ZestSSH shows ' +
        'another port there, set that port in the ZestSSH settings of this AI app. ' + NOTHING_SENT;
    case 'token':
      return 'ZestSSH refused the token this AI app has. In ZestSSH (Settings > AI apps), choose Add an AI app for a new token and ' +
        'paste it into the ZestSSH settings of this AI app (Claude Desktop: Settings > Extensions > ZestSSH > ' +
        'Configure). Removing an app in ZestSSH ends its token. ' + NOTHING_SENT;
    case 'foreign':
      return `Another program answers on ${at}, not ZestSSH's AI apps server. Check the port ZestSSH shows in ` +
        'Settings > AI apps and set the same one in the ZestSSH settings of this AI app. ' + NOTHING_SENT;
    case 'unproven':
      return `The program answering on ${at} did not show that it is ZestSSH, so this AI app's token was not sent ` +
        'to it. If it is ZestSSH, update ZestSSH to 5.0 or later. Otherwise another program has that port: check ' +
        'the port ZestSSH shows in Settings > AI apps and set the same one in the ZestSSH settings of this AI app. ' +
        NOTHING_SENT;
    case 'unknown-token':
      return `ZestSSH on ${at} does not know this AI app's token, so it was not sent. In ZestSSH (Settings > AI ` +
        'apps), choose Add an AI app for a new token and paste it into the ZestSSH settings of this AI app ' +
        '(Claude Desktop: Settings > Extensions > ZestSSH > Configure). Removing an app in ZestSSH ends its token. ' +
        NOTHING_SENT;
    case 'busy':
      return 'ZestSSH is busy with other requests from AI apps. Try again in a few seconds. ' + NOTHING_SENT;
    case 'timeout':
      return `ZestSSH did not answer in time (${at}). Check that ZestSSH is open and not stuck, then try again.`;
    case 'dropped':
      return 'The connection to ZestSSH closed before it answered (ZestSSH may have quit, locked or turned AI ' +
        'apps off). Whether this request was carried out is not known: before running a command again, check ' +
        'its session in ZestSSH.';
    default:
      return `ZestSSH answered in a way this extension does not understand (${failure.detail || 'unknown'}). ` +
        'Update ZestSSH and this extension, then try again.';
  }
}

// ── ZestSSH (upstream) ───────────────────────────────────────────────

const agent = new http.Agent({ keepAlive: false });

/// A header value: a tool's name as it is where it is plain ASCII, else in base64 (as the
/// 2026-07-28 revision writes a name that is not).
function headerName(name) {
  return /^[\x20-\x7e]*$/.test(name) ? name : `=?base64?${Buffer.from(name, 'utf8').toString('base64')}?=`;
}

/// The token's SHA-256, as ZestSSH keeps it: the key of ZestSSH's proof.
const tokenHash = crypto.createHash('sha256').update(config.token, 'utf8').digest('hex');

/// What ZestSSH's proof for [nonce] is where it listens on the port set here.
function expectedProof(nonce) {
  return crypto
    .createHmac('sha256', Buffer.from(tokenHash, 'utf8'))
    .update(`${PROOF_LABEL}\n127.0.0.1:${config.port}\n${nonce}`, 'utf8')
    .digest();
}

/// Asks the program on the port to prove it is ZestSSH, with no token. Resolves with null where it
/// did, else with the failure ({ kind: 'down' } where nothing listens).
function prove() {
  const nonce = crypto.randomBytes(32).toString('hex');
  return new Promise((resolve) => {
    let settled = false;
    const done = (value) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };
    const req = http.request(
      { host: '127.0.0.1', port: config.port, path: `${PROOF_PATH}?nonce=${nonce}`, method: 'GET', agent },
      (res) => {
        const chunks = [];
        let size = 0;
        res.on('data', (c) => {
          size += c.length;
          // (A proof list is short; a program that sends more is not ZestSSH.)
          if (size > 64 * 1024) {
            req.destroy();
            done({ kind: 'unproven' });
          } else {
            chunks.push(c);
          }
        });
        res.on('error', () => done({ kind: 'unproven' }));
        res.on('end', () => {
          let proofs = null;
          try {
            const json = JSON.parse(Buffer.concat(chunks).toString('utf8'));
            if (json && Array.isArray(json.proofs)) proofs = json.proofs;
          } catch {
            proofs = null;
          }
          if (res.statusCode !== 200 || proofs === null) return done({ kind: 'unproven' });
          const expected = expectedProof(nonce);
          const matches = proofs.some((p) => {
            if (typeof p !== 'string' || !/^[0-9a-f]{64}$/.test(p)) return false;
            return crypto.timingSafeEqual(Buffer.from(p, 'hex'), expected);
          });
          done(matches ? null : { kind: 'unknown-token' });
        });
      },
    );
    req.setTimeout(QUICK_TIMEOUT_MS, () => {
      req.destroy();
      done({ kind: 'timeout' });
    });
    req.on('error', (e) => done({ kind: e.code === 'ECONNREFUSED' ? 'down' : 'unproven' }));
    req.end();
  });
}

/// Sends one JSON-RPC message to ZestSSH, once the program on the port proved it is ZestSSH.
/// Resolves with { status, json } or { failure }.
async function post(message, options = {}) {
  if (config.problem) return { failure: { kind: 'config' } };
  const unproven = await prove();
  if (unproven) return { failure: unproven };
  return sendWithToken(message, options);
}

/// Sends [message] with the token to whatever answers on the port: only after [prove].
function sendWithToken(message, { timeoutMs, toolName } = {}) {
  const body = Buffer.from(JSON.stringify(message), 'utf8');
  const headers = {
    'content-type': 'application/json',
    accept: 'application/json, text/event-stream',
    'content-length': String(body.length),
    authorization: `Bearer ${config.token}`,
    'mcp-protocol-version': UPSTREAM_VERSION,
    'mcp-method': message.method,
  };
  if (toolName !== undefined) headers['mcp-name'] = headerName(toolName);
  return new Promise((resolve) => {
    let settled = false;
    const done = (value) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };
    const req = http.request(
      { host: '127.0.0.1', port: config.port, path: MCP_PATH, method: 'POST', headers, agent },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('error', () => done({ failure: { kind: 'dropped' } }));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          if (text.trim() !== '') {
            try {
              json = JSON.parse(text);
            } catch {
              json = null;
            }
          }
          done({ status: res.statusCode, json, text });
        });
      },
    );
    if (timeoutMs) {
      req.setTimeout(timeoutMs, () => {
        req.destroy();
        done({ failure: { kind: 'timeout' } });
      });
    }
    req.on('error', (e) => {
      // Refused: nothing listens there, so nothing was received.
      if (e.code === 'ECONNREFUSED') return done({ failure: { kind: 'down' } });
      done({ failure: { kind: 'dropped', detail: e.code } });
    });
    req.end(body);
  });
}

/// What a reply from ZestSSH is: { result }, { error } (a JSON-RPC error for this request, passed on
/// as it is), or { failure }.
function readReply(reply, upstreamId) {
  if (reply.failure) return { failure: reply.failure };
  const { status, json } = reply;
  // A JSON-RPC answer to this request, whatever the status (the 2026-07-28 revision answers an
  // unknown tool with 400, an unknown method with 404).
  if (json && json.jsonrpc === '2.0' && json.id === upstreamId) {
    if (json.error) return { error: json.error };
    if (Object.prototype.hasOwnProperty.call(json, 'result')) return { result: json.result };
  }
  if (status === 401) return { failure: { kind: 'token' } };
  if (status === 403 || status === 404 || status === 405) return { failure: { kind: 'foreign' } };
  if (status === 503) return { failure: { kind: 'busy' } };
  if (status === 408) return { failure: { kind: 'timeout' } };
  return { failure: { kind: 'other', detail: `HTTP ${status}` } };
}

const instance = crypto.randomBytes(6).toString('hex');
let upstreamCount = 0;
const nextUpstreamId = () => `zb-${instance}-${++upstreamCount}`;

/// The AI app, as ZestSSH is told of it: ZestSSH shows this name in its questions and keeps the
/// hosts the person lets it use under it.
let clientInfo = { name: 'ZestSSH extension', version: BRIDGE_VERSION };

/// Calls ZestSSH's [method] with [params] for the AI app.
async function callUpstream(method, params, { timeoutMs, toolName, onSent } = {}) {
  const id = nextUpstreamId();
  if (onSent) onSent(id);
  const message = {
    jsonrpc: '2.0',
    id,
    method,
    params: {
      ...(params || {}),
      _meta: {
        ...((params && params._meta) || {}),
        [META_VERSION]: UPSTREAM_VERSION,
        [META_CAPABILITIES]: {},
        [META_CLIENT_INFO]: clientInfo,
      },
    },
  };
  const reply = readReply(await post(message, { timeoutMs, toolName }), id);
  noteHealth(reply);
  return reply;
}

// ── Whether ZestSSH answers, and the tool list the AI app was given ──

let health = 'unknown';
let givenTools = null;
let lastGoodTools = null;
let probeTimer = null;
let probeDelay = PROBE_FIRST_MS;

/// The tools the AI app was given came from the copy (or an older answer), not from ZestSSH just
/// then: once ZestSSH answers, its list is compared with them.
let givenFromCopy = false;

/// ZestSSH's tools, compared with those the AI app was given: where they differ, the AI app is told
/// to list them again. False where ZestSSH did not answer.
let refreshing = null;
function refreshTools() {
  if (!refreshing) refreshing = compareTools().finally(() => (refreshing = null));
  return refreshing;
}

async function compareTools() {
  const reply = await callUpstream('tools/list', {}, { timeoutMs: QUICK_TIMEOUT_MS });
  if (!(reply.result && Array.isArray(reply.result.tools))) return reply;
  lastGoodTools = reply.result.tools;
  // (givenTools is null until the AI app listed the tools: nothing to tell it before.)
  if (givenFromCopy && givenTools !== null && JSON.stringify(givenTools) !== JSON.stringify(lastGoodTools)) {
    log('ZestSSH offers other tools than those listed; asking the AI app to list them again');
    send({ jsonrpc: '2.0', method: 'notifications/tools/list_changed' });
  }
  givenFromCopy = false;
  return reply;
}

function noteHealth(reply) {
  const was = health;
  health = reply.failure ? reply.failure.kind : 'up';
  if (was !== health) {
    if (health === 'up') {
      log(`ZestSSH answers on 127.0.0.1:${config.port}`);
      // Back (or there for the first time) after the AI app was given the copy: compare now, not
      // only when a probe would have.
      if (givenFromCopy) setImmediate(() => refreshTools().catch(() => {}));
    } else if (health === 'down') {
      log(`ZestSSH is not answering on 127.0.0.1:${config.port}; looking again from time to time`);
    } else if (health === 'token') {
      log('ZestSSH refused the token (Settings > AI apps shows the current one)');
    } else if (health === 'unproven') {
      log(`the program on 127.0.0.1:${config.port} did not prove it is ZestSSH; the token was not sent`);
    } else if (health === 'unknown-token') {
      log(`ZestSSH on 127.0.0.1:${config.port} does not know this token; the token was not sent`);
    } else if (health !== 'config') {
      log(`ZestSSH: ${health}`);
    }
  }
  // A token or a setting that is wrong stays wrong until the AI app starts this again with new ones.
  if (health === 'up' || health === 'token' || health === 'config') {
    stopProbe();
  } else {
    startProbe();
  }
}

function stopProbe() {
  if (probeTimer) clearTimeout(probeTimer);
  probeTimer = null;
  probeDelay = PROBE_FIRST_MS;
}

/// Looks again later (the tool list, compared as [refreshTools] does).
function startProbe() {
  if (probeTimer) return;
  probeTimer = setTimeout(async () => {
    // (Not yet null while it asks: a failure noted meanwhile does not start a second one.)
    const reply = await refreshTools();
    probeTimer = null;
    if (reply.result) return;
    probeDelay = Math.min(probeDelay * 2, PROBE_MAX_MS);
    noteHealth(reply);
  }, probeDelay);
  probeTimer.unref();
}

// ── The AI app (downstream, stdio) ───────────────────────────────────

/// The AI app speaks the 2026-07-28 revision (its requests carry it in _meta) rather than a 2025 one.
let stateless = false;

function send(message) {
  process.stdout.write(`${JSON.stringify(message)}\n`);
}

function answer(id, result) {
  send({ jsonrpc: '2.0', id, result });
}

function fail(id, code, message, data) {
  const error = { code, message };
  if (data !== undefined) error.data = data;
  send({ jsonrpc: '2.0', id, error });
}

/// A result of the 2026-07-28 revision for an AI app of the 2025 ones: without its own fields.
function plainResult(result) {
  if (stateless || !result || typeof result !== 'object') return result;
  const { resultType, ttlMs, cacheScope, ...rest } = result;
  return rest;
}

/// Tool calls under way: the AI app's request id (as JSON) to ZestSSH's, so that a cancellation is
/// passed on, and the ids cancelled, whose answer is not sent.
const running = new Map();
const cancelled = new Set();

const snapshot = readSnapshot();

async function serverInfo() {
  const info = { name: BRIDGE_NAME, title: 'ZestSSH', version: BRIDGE_VERSION };
  // The instructions ZestSSH gives, where it answers; else the copy.
  const reply = await callUpstream('server/discover', {}, { timeoutMs: QUICK_TIMEOUT_MS });
  let instructions = snapshot.instructions;
  if (reply.result && typeof reply.result.instructions === 'string') {
    instructions = reply.result.instructions;
    const meta = reply.result._meta && reply.result._meta[META_SERVER_INFO];
    if (meta && typeof meta.version === 'string') log(`ZestSSH ${meta.version}`);
  }
  return { info, instructions };
}

async function listTools(id) {
  const reply = await callUpstream('tools/list', {}, { timeoutMs: QUICK_TIMEOUT_MS });
  let tools;
  // How long a client of the 2026-07-28 revision may keep the list: as ZestSSH says, or, for the
  // copy, a few seconds (ZestSSH may answer again soon, with its own).
  let ttlMs = 5000;
  if (reply.result && Array.isArray(reply.result.tools)) {
    tools = reply.result.tools;
    lastGoodTools = tools;
    givenFromCopy = false;
    if (typeof reply.result.ttlMs === 'number') ttlMs = reply.result.ttlMs;
  } else {
    // ZestSSH is not answering (or refused): the tools it gave last, or the copy. A call says why.
    tools = lastGoodTools || snapshot.tools;
    givenFromCopy = true;
    if (reply.error) log(`tools/list: ZestSSH answered an error (${reply.error.code})`);
  }
  givenTools = tools;
  answer(id, stateless ? { resultType: 'complete', tools, ttlMs, cacheScope: 'private' } : { tools });
}

async function callTool(id, params) {
  const name = params && params.name;
  if (typeof name !== 'string') return fail(id, -32602, 'name is missing');
  const key = JSON.stringify(id);
  const reply = await callUpstream('tools/call', params, {
    toolName: name,
    onSent: (upstreamId) => running.set(key, upstreamId),
  });
  running.delete(key);
  if (cancelled.delete(key)) return;
  if (reply.failure) {
    const result = { content: [{ type: 'text', text: failureText(reply.failure) }], isError: true };
    return answer(id, stateless ? { resultType: 'complete', ...result } : result);
  }
  if (reply.error) return send({ jsonrpc: '2.0', id, error: reply.error });
  answer(id, plainResult(reply.result));
}

/// Tells ZestSSH the AI app gave up on the call [key] (the AI app's request id, as JSON): ZestSSH
/// takes back a question still waiting for the person, and its answer is not sent on.
function cancelRunning(key, reason) {
  const upstreamId = running.get(key);
  if (!upstreamId) return Promise.resolve();
  cancelled.add(key);
  running.delete(key);
  const params = {
    requestId: upstreamId,
    _meta: { [META_VERSION]: UPSTREAM_VERSION, [META_CAPABILITIES]: {}, [META_CLIENT_INFO]: clientInfo },
  };
  if (typeof reason === 'string') params.reason = reason;
  return post({ jsonrpc: '2.0', method: 'notifications/cancelled', params });
}

function cancel(params) {
  const requestId = params && params.requestId;
  if (requestId === undefined || requestId === null) return;
  cancelRunning(JSON.stringify(requestId), params.reason);
}

function takeClientInfo(info) {
  if (!info || typeof info !== 'object') return;
  const name = typeof info.title === 'string' && info.title.trim() !== '' ? info.title : info.name;
  if (typeof name !== 'string' || name.trim() === '') return;
  clientInfo = { name, version: typeof info.version === 'string' ? info.version : '' };
}

async function handle(message) {
  if (Array.isArray(message)) return fail(null, -32600, 'Batches are not supported');
  if (!message || typeof message !== 'object' || message.jsonrpc !== '2.0') {
    return fail(null, -32600, 'Not a JSON-RPC 2.0 message');
  }
  const { method, id, params } = message;
  if (typeof method !== 'string') return; // A response from the AI app: none is asked for.
  const isRequest = Object.prototype.hasOwnProperty.call(message, 'id');

  if (!isRequest) {
    // (notifications/initialized and the rest need nothing.)
    if (method === 'notifications/cancelled') cancel(params);
    return;
  }

  // The 2026-07-28 revision: no initialize, each request says its revision and its client.
  const meta = params && params._meta;
  if (meta && typeof meta === 'object' && Object.prototype.hasOwnProperty.call(meta, META_VERSION)) {
    if (meta[META_VERSION] !== STATELESS_VERSION) {
      return fail(id, -32022, 'Unsupported protocol version', {
        supported: [STATELESS_VERSION, ...HANDSHAKE_VERSIONS],
        requested: meta[META_VERSION],
      });
    }
    stateless = true;
    takeClientInfo(meta[META_CLIENT_INFO]);
  }

  switch (method) {
    case 'initialize': {
      const asked = params && params.protocolVersion;
      takeClientInfo(params && params.clientInfo);
      const { info, instructions } = await serverInfo();
      return answer(id, {
        protocolVersion: HANDSHAKE_VERSIONS.includes(asked) ? asked : HANDSHAKE_VERSIONS[0],
        capabilities: { tools: { listChanged: true } },
        serverInfo: info,
        instructions,
      });
    }
    case 'server/discover': {
      const { info, instructions } = await serverInfo();
      return answer(id, {
        resultType: 'complete',
        supportedVersions: [STATELESS_VERSION, ...HANDSHAKE_VERSIONS],
        capabilities: { tools: { listChanged: true } },
        ttlMs: 60000,
        cacheScope: 'private',
        instructions,
        _meta: { [META_SERVER_INFO]: info },
      });
    }
    case 'ping':
      return answer(id, {});
    case 'tools/list':
      return listTools(id);
    case 'tools/call':
      return callTool(id, params);
    default:
      return fail(id, -32601, `Method not found: ${method}`);
  }
}

function main() {
  if (config.problem) {
    log(`ZestSSH bridge ${BRIDGE_VERSION}: ${config.problem}`);
  } else {
    log(`ZestSSH bridge ${BRIDGE_VERSION}: forwarding to http://127.0.0.1:${config.port}${MCP_PATH}`);
  }
  const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  lines.on('line', (line) => {
    if (line.trim() === '') return;
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      return fail(null, -32700, 'Parse error');
    }
    handle(message).catch((e) => {
      log(`a request failed inside the bridge (${e && e.name})`);
      if (message && message.id !== undefined) fail(message.id, -32603, 'The ZestSSH bridge could not handle this request.');
    });
  });
  // The AI app closed stdin: it is done with this server. A call still waiting for the person is
  // taken back in ZestSSH first (a second at most), so no question stays up for an app that left.
  lines.on('close', () => {
    const waits = [...running.keys()].map((key) => cancelRunning(key, 'The AI app closed.'));
    const exit = () => process.exit(0);
    setTimeout(exit, 1000).unref();
    Promise.all(waits).then(exit, exit);
  });
}

main();
