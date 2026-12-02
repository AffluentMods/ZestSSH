// Drives the ZestSSH bridge (bundle/server/index.js) over stdio with the official MCP TypeScript
// SDK's client, as Claude Desktop starts an extension's server, and prints one JSON report line.
// Run by bridge_harness_test.dart, which runs ZestSSH's MCP server and answers the lines this
// prints starting with @@ (stop, start) on this program's stdin.
//
//   node bridge_client.mjs app <port> <token>       the app's real MCP server on <port>
//   node bridge_client.mjs standin <port> <token>   nothing on <port> until @@start, then a stand-in

import { createInterface } from 'node:readline';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/sdk/client/index.js';
import { StdioClientTransport, getDefaultEnvironment } from '@modelcontextprotocol/sdk/client/stdio.js';
import { ToolListChangedNotificationSchema } from '@modelcontextprotocol/sdk/types.js';

const here = dirname(fileURLToPath(import.meta.url));
const bridge = join(here, '..', 'bundle', 'server', 'index.js');
const [mode, port, token] = process.argv.slice(2);
const report = { mode, steps: [], bridgeLog: [] };

// Lines from the harness, one at a time.
const input = createInterface({ input: process.stdin });
const waiting = [];
const received = [];
input.on('line', (line) => (waiting.length ? waiting.shift()(line) : received.push(line)));
const nextLine = () => (received.length ? Promise.resolve(received.shift()) : new Promise((r) => waiting.push(r)));

/// Asks the harness to do [what] (stop, start) and waits for it to be done.
async function harness(what) {
  process.stdout.write(`@@${what}\n`);
  const line = await nextLine();
  report.steps.push({ name: `harness: ${what}`, ok: line === 'ok', value: line });
}

async function step(name, expect, run) {
  try {
    const value = await run();
    report.steps.push({ name, ok: Boolean(expect(value, null)), value: summary(value) });
  } catch (e) {
    report.steps.push({ name, ok: Boolean(expect(null, e)), error: String(e?.message ?? e), code: e?.code });
  }
}

/// A tool result or a tool list, cut down for the report.
function summary(v) {
  if (v && Array.isArray(v.tools)) return { tools: v.tools.map((t) => t.name) };
  if (v && Array.isArray(v.content)) {
    return { isError: v.isError ?? false, text: v.content.map((c) => c.text).join('\n').slice(0, 400) };
  }
  return v;
}

const textOf = (r) => (r?.content ?? []).map((c) => c.text).join('\n');

/// A client of a bridge started with [withToken] (null: none set) on [withPort].
async function connect(name, { withToken = token, withPort = port } = {}) {
  const env = { ...getDefaultEnvironment(), ZESTSSH_PORT: String(withPort) };
  if (withToken !== null) env.ZESTSSH_TOKEN = withToken;
  const transport = new StdioClientTransport({ command: process.execPath, args: [bridge], env, stderr: 'pipe' });
  transport.stderr?.on('data', (d) => {
    for (const line of String(d).split('\n')) if (line.trim()) report.bridgeLog.push(`${name}: ${line.trim()}`);
  });
  const client = new Client({ name: 'zestssh-bridge-test', title: 'Bridge test', version: '1.0.0' });
  const changed = [];
  client.setNotificationHandler(ToolListChangedNotificationSchema, () => changed.push(Date.now()));
  await client.connect(transport);
  return { client, transport, changed };
}

const expectedTools = [
  'list_hosts', 'list_sessions', 'open_session', 'read_output', 'run_command',
  'list_scripts', 'run_script', 'read_script', 'propose_script',
];
const sameNames = (v) => JSON.stringify(v?.tools?.map((t) => t.name)) === JSON.stringify(expectedTools);

async function appMode() {
  let main;
  await step('initialize (ZestSSH running)', (v) => v?.server?.name === 'zestssh' &&
    /^ZestSSH is the SSH client/.test(v?.instructions ?? '') && v?.listChanged === true, async () => {
    main = await connect('main');
    return {
      server: main.client.getServerVersion(),
      instructions: main.client.getInstructions(),
      listChanged: main.client.getServerCapabilities()?.tools?.listChanged,
      protocol: main.transport.protocolVersion ?? null,
    };
  });
  await step('tools/list: the 9 tools with their hints', (v) => sameNames(v) &&
    v.tools.every((t) => typeof t.title === 'string' && typeof t.annotations?.readOnlyHint === 'boolean' &&
      typeof t.annotations?.destructiveHint === 'boolean') &&
    v.tools.find((t) => t.name === 'run_command').annotations.destructiveHint === true &&
    v.tools.find((t) => t.name === 'list_hosts').annotations.readOnlyHint === true, () => main.client.listTools());
  await step('tools/call list_hosts (read-only): the hosts the app may see', (v) => v?.isError !== true &&
    /web-01/.test(textOf(v)) && /db-01/.test(textOf(v)) && v?.structuredContent?.hosts?.length === 2,
  () => main.client.callTool({ name: 'list_hosts', arguments: {} }));
  await step('tools/call list_hosts with a query', (v) => v?.structuredContent?.hosts?.length === 1 &&
    /web-01/.test(textOf(v)), () => main.client.callTool({ name: 'list_hosts', arguments: { query: 'web' } }));
  await step('tools/call list_sessions (read-only)', (v) => v?.isError !== true,
    () => main.client.callTool({ name: 'list_sessions', arguments: {} }));
  await step('tools/call with a wrong argument: the app says what is wrong', (v) => v?.isError === true &&
    /host_id/.test(textOf(v)), () => main.client.callTool({ name: 'open_session', arguments: {} }));
  await step('tools/call of an unknown tool: the app\'s JSON-RPC error, passed on', (v, e) =>
    e != null && /Unknown tool/.test(String(e.message)), () => main.client.callTool({ name: 'nope', arguments: {} }));
  // A call that asks the person, given up on by the client after 1.5 s: the bridge passes the
  // cancellation on, and the app takes its question back (the harness checks).
  await harness('expect-question');
  await step('tools/call open_session given up after 1.5 s (cancelled)', (v, e) => e != null,
    () => main.client.callTool({ name: 'open_session', arguments: { host_id: 'h1' } }, undefined, { timeout: 1500 }));
  await harness('question-taken-back');

  // ZestSSH stops (AI apps turned off, as quitting it does): the bridge says so, and still lists.
  await harness('stop');
  await step('tools/call while ZestSSH is not running: says so', (v) => v?.isError === true &&
    /ZestSSH is not answering/.test(textOf(v)) && /Settings > AI apps/.test(textOf(v)),
  () => main.client.callTool({ name: 'list_hosts', arguments: {} }));
  await step('tools/list while ZestSSH is not running: still the tools', sameNames, () => main.client.listTools());
  await step('ping while ZestSSH is not running', (v) => v != null, () => main.client.ping());

  // ZestSSH comes back on the same port with the same token: the same bridge carries on.
  await harness('start');
  await step('tools/call list_hosts after ZestSSH came back', (v) => v?.isError !== true &&
    v?.structuredContent?.hosts?.length === 2, () => main.client.callTool({ name: 'list_hosts', arguments: {} }));

  // The AI app quits while a question is up: the bridge takes it back before it exits.
  await harness('expect-question');
  const pending = main.client.callTool({ name: 'open_session', arguments: { host_id: 'h2' } }).catch(() => null);
  await new Promise((r) => setTimeout(r, 700));
  await main.client.close();
  await pending;
  await harness('question-taken-back');

  const wrong = await connect('wrong-token', { withToken: 'zmcp_not-the-token' });
  await step('wrong token: tools still listed', sameNames, () => wrong.client.listTools());
  // (ZestSSH's proof does not match a token it does not know: the token is not even sent.)
  await step('wrong token: a call says ZestSSH does not know it', (v) => v?.isError === true &&
    /does not know this AI app's token/.test(textOf(v)), () => wrong.client.callTool({ name: 'list_hosts', arguments: {} }));
  await wrong.client.close();

  const none = await connect('no-token', { withToken: null });
  await step('no token set: a call says where to get one', (v) => v?.isError === true &&
    /No ZestSSH token is set/.test(textOf(v)), () => none.client.callTool({ name: 'list_hosts', arguments: {} }));
  await none.client.close();

  const pasted = await connect('pasted-header', { withToken: `Authorization: Bearer ${token}` });
  await step('token pasted with its header: taken', (v) => v?.structuredContent?.hosts?.length === 2,
    () => pasted.client.callTool({ name: 'list_hosts', arguments: {} }));
  await pasted.client.close();

  const badPort = await connect('bad-port', { withPort: '80' });
  await step('a port below 1024: a call says so', (v) => v?.isError === true && /not a port from 1024/.test(textOf(v)),
    () => badPort.client.callTool({ name: 'list_hosts', arguments: {} }));
  await badPort.client.close();
}

async function standinMode() {
  // Nothing listens on <port> yet: ZestSSH not running when the AI app starts.
  let c;
  await step('initialize with ZestSSH not running', (v) => v?.server?.name === 'zestssh' &&
    /^ZestSSH is the SSH client/.test(v?.instructions ?? ''), async () => {
    c = await connect('standin');
    return { server: c.client.getServerVersion(), instructions: c.client.getInstructions() };
  });
  await step('tools/list with ZestSSH not running: the copy of its tools', sameNames, () => c.client.listTools());
  await step('tools/call with ZestSSH not running: says so', (v) => v?.isError === true &&
    /ZestSSH is not answering on this computer \(127\.0\.0\.1:/.test(textOf(v)),
  () => c.client.callTool({ name: 'list_hosts', arguments: {} }));
  // Then a server with other tools starts there. The first call that reaches it makes the bridge
  // compare the tools at once (not at its next look), and say the list changed.
  await harness('start');
  await step('tools/call echo as soon as the server answers', (v) => v?.isError !== true && textOf(v) === 'echo: hi',
    () => c.client.callTool({ name: 'echo', arguments: { text: 'hi' } }));
  await step('tools/list_changed within 1.5 s of that call', (v) => v === true, async () => {
    for (let i = 0; i < 15 && c.changed.length === 0; i++) await new Promise((r) => setTimeout(r, 100));
    return c.changed.length > 0;
  });
  await step('tools/list again: the server\'s tools', (v) => v?.tools?.some((t) => t.name === 'echo'),
    () => c.client.listTools());
  await c.client.close();

  // A bridge that finds the server only by looking again (no call in between): list_changed too.
  // (The server stops and a new bridge starts while nothing answers; the server starts again.)
  await harness('stop');
  let d;
  await step('a second bridge, ZestSSH not running: the copy of its tools', sameNames, async () => {
    d = await connect('standin-2');
    return d.client.listTools();
  });
  await harness('start');
  await step('tools/list_changed when the bridge looks again (2 s, then 4 s)', (v) => v === true, async () => {
    for (let i = 0; i < 150 && d.changed.length === 0; i++) await new Promise((r) => setTimeout(r, 100));
    return d.changed.length > 0;
  });
  await d.client.close();
}

/// The 2.x client (@modelcontextprotocol/client), in its default, auto (it may speak the 2026-07-28
/// revision, no initialize) and pinned to 2026-07-28: the bridge answers each.
async function modernMode() {
  const { Client: Client2 } = await import('@modelcontextprotocol/client');
  const { StdioClientTransport: Stdio2 } = await import('@modelcontextprotocol/client/stdio');
  for (const negotiation of ['default', 'auto', 'pin']) {
    const env = { ...process.env, ZESTSSH_PORT: String(port), ZESTSSH_TOKEN: token };
    const transport = new Stdio2({ command: process.execPath, args: [bridge], env, stderr: 'pipe' });
    transport.stderr?.on('data', (d) => {
      for (const line of String(d).split('\n')) if (line.trim()) report.bridgeLog.push(`2.x ${negotiation}: ${line.trim()}`);
    });
    const options = negotiation === 'default'
      ? undefined
      : { versionNegotiation: { mode: negotiation === 'pin' ? { pin: '2026-07-28' } : 'auto' } };
    const client = new Client2({ name: 'zestssh-bridge-test', title: 'Bridge test', version: '2.0.0' }, options);
    await step(`2.x client (${negotiation}): connect`, (v) => v != null, async () => {
      await client.connect(transport);
      return { negotiated: client.getNegotiatedProtocolVersion?.() ?? null, era: client.getProtocolEra?.() ?? null };
    });
    await step(`2.x client (${negotiation}): tools/list`, sameNames, () => client.listTools());
    await step(`2.x client (${negotiation}): tools/call list_hosts`, (v) => v?.isError !== true &&
      v?.structuredContent?.hosts?.length === 2, () => client.callTool({ name: 'list_hosts', arguments: {} }));
    await client.close();
  }
}

try {
  if (mode === 'app') await appMode();
  else if (mode === 'modern') await modernMode();
  else await standinMode();
} catch (e) {
  report.steps.push({ name: 'unexpected', ok: false, error: String(e?.stack ?? e) });
}
report.ok = report.steps.length > 0 && report.steps.every((s) => s.ok);
process.stdout.write(`${JSON.stringify(report)}\n`);
process.exit(0);
