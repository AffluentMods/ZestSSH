// The bridge sends its token only to a program that proves it is ZestSSH (GET /mcp/proof). Node's
// own test runner and modules only, nothing to install:
//
//   node --test tool/mcpb/test/bridge_proof_test.mjs
//
// Each test starts a stand-in for what listens on the port (a program that is not ZestSSH, one that
// passes the question on to ZestSSH on another port, and one that answers as ZestSSH does), starts the
// bridge against it, makes one tool call over stdio and looks at what reached the stand-in. The
// app's side of the proof is tested in test/features/mcp/mcp_server_test.dart. Tokens are made up.

import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import http from 'node:http';
import path from 'node:path';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = 'zmcp_made-up-bridge-proof-token';
const LABEL = 'zestssh-mcp-proof-1';

function proofOf(token, port, nonce) {
  const key = Buffer.from(crypto.createHash('sha256').update(token, 'utf8').digest('hex'), 'utf8');
  return crypto.createHmac('sha256', key).update(`${LABEL}\n127.0.0.1:${port}\n${nonce}`, 'utf8').digest('hex');
}

/// A stand-in on a free port: [answerProof] gives the body of a proof (or null for 404). Every
/// Authorization header that reaches it is kept in [seen].
async function standIn(answerProof) {
  const seen = [];
  const server = http.createServer((req, res) => {
    if (req.headers.authorization) seen.push(req.headers.authorization);
    const url = new URL(req.url, 'http://127.0.0.1');
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      if (url.pathname === '/mcp/proof') {
        const proof = answerProof(url.searchParams.get('nonce') || '', server.address().port);
        if (proof === null) {
          res.writeHead(404).end();
        } else {
          res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(proof));
        }
        return;
      }
      if (url.pathname !== '/mcp') return res.writeHead(404).end();
      const message = JSON.parse(body);
      res.writeHead(200, { 'content-type': 'application/json' }).end(
        JSON.stringify({ jsonrpc: '2.0', id: message.id, result: { content: [{ type: 'text', text: 'served' }] } }),
      );
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return { server, seen, port: server.address().port };
}

/// Starts the bridge against [port], makes one tool call, and returns its answer's text.
async function callThroughBridge(port) {
  const bridge = spawn(process.execPath, [path.join(here, '..', 'bundle', 'server', 'index.js')], {
    env: { ...process.env, ZESTSSH_TOKEN: TOKEN, ZESTSSH_PORT: String(port) },
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  try {
    const line = await new Promise((resolve, reject) => {
      let out = '';
      const timer = setTimeout(() => reject(new Error('no answer from the bridge')), 15000);
      bridge.stdout.on('data', (c) => {
        out += c;
        const end = out.indexOf('\n');
        if (end >= 0) {
          clearTimeout(timer);
          resolve(out.slice(0, end));
        }
      });
      bridge.stdin.write(
        `${JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'list_hosts', arguments: {} } })}\n`,
      );
    });
    const reply = JSON.parse(line);
    return reply.result.content[0].text;
  } finally {
    bridge.kill();
  }
}

test('a program that is not ZestSSH (no proof) is never given the token', async () => {
  const { server, seen, port } = await standIn(() => null);
  try {
    const text = await callThroughBridge(port);
    assert.match(text, /did not show that it is ZestSSH/);
    assert.deepEqual(seen, []);
  } finally {
    server.close();
  }
});

test('a program that makes up a proof is never given the token', async () => {
  const { server, seen, port } = await standIn(() => ({ proofs: [crypto.randomBytes(32).toString('hex')] }));
  try {
    const text = await callThroughBridge(port);
    assert.match(text, /does not know this AI app's token/);
    assert.deepEqual(seen, []);
  } finally {
    server.close();
  }
});

test('a program that passes the question on to ZestSSH on another port is never given the token', async () => {
  // ZestSSH's own proof, made where it listens: on a port that is not the one the bridge called.
  const { server, seen, port } = await standIn((nonce, at) => ({ proofs: [proofOf(TOKEN, at + 1, nonce)] }));
  try {
    const text = await callThroughBridge(port);
    assert.match(text, /does not know this AI app's token/);
    assert.deepEqual(seen, []);
  } finally {
    server.close();
  }
});

test('ZestSSH, which proves it holds the token\'s hash, is given the token and serves the call', async () => {
  const { server, seen, port } = await standIn((nonce, at) => ({
    proofs: [proofOf('zmcp_another-app', at, nonce), proofOf(TOKEN, at, nonce)],
  }));
  try {
    const text = await callThroughBridge(port);
    assert.equal(text, 'served');
    assert.deepEqual(seen, [`Bearer ${TOKEN}`]);
  } finally {
    server.close();
  }
});
