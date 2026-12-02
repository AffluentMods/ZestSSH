# ZestSSH for Claude: the desktop extension and the plugin

ZestSSH runs an MCP server inside the app, on `http://127.0.0.1:<port>/mcp` (port 47390 unless the person changed it), answering only a request with the person's token (`Authorization: Bearer zmcp_...`). Claude Code and most editors reach it over HTTP directly (Settings > AI apps gives the lines). Claude Desktop and Claude's plugins start MCP servers as programs instead, so this folder holds a small program that does: a bridge from stdio to ZestSSH's endpoint.

```
tool/mcpb/
  bundle/                 what is packed into the .mcpb (Claude Desktop extension)
    manifest.json         MCPB manifest 0.3; its tools list is written by build.mjs
    icon.png              512 x 512, from assets/ZestSSH.png
    server/index.js       the bridge (Node.js, CommonJS, no dependencies)
    server/tools.json     a copy of the app's tool list and instructions (see below)
  plugin/                 the same bridge as a Claude plugin (what the directory takes now)
    .claude-plugin/plugin.json
    .mcp.json             node ${CLAUDE_PLUGIN_ROOT}/server/index.js
    README.md             the listing's text, with its Privacy Policy section
    icon.png, server/     copies of bundle/'s, kept the same by build.mjs
  build.mjs               keeps the copies up to date, validates and packs
  test/                   the end to end test (bridge_harness_test.dart, bridge_client.mjs), the proof's (bridge_proof_test.mjs)
  LISTING.md              the directory listing's text, the privacy policy's part, the steps to submit
```

## How the bridge works

- The AI app speaks MCP to it over stdio (a JSON-RPC message a line): the 2025 revisions (`initialize` first) or 2026-07-28 (no `initialize`).
- It sends each request to ZestSSH over HTTP in the 2026-07-28 revision, which has no session: every request names the revision and the AI app (`clientInfo`, which ZestSSH shows in its questions and keeps the app's host scope under). ZestSSH quitting and starting again between two requests changes nothing; there is nothing to reconnect.
- Settings come from the environment, which the extension and the plugin fill from what the person typed: `ZESTSSH_TOKEN` (required; a pasted `Bearer ...` or `Authorization: Bearer ...` line is taken too) and `ZESTSSH_PORT` (default 47390, 1024 to 65535).
- Before each request that carries the token it asks the program on the port to prove it is ZestSSH, with no token: `GET /mcp/proof?nonce=<64 hex>`, answered by ZestSSH 5.0 and later with `{"proofs": [...]}`, one HMAC-SHA-256 per AI app, keyed by that app's token's SHA-256 (which ZestSSH keeps) over `zestssh-mcp-proof-1`, `127.0.0.1:<port>` and the nonce, a line each. The token is sent only where one matches. Loopback ports are shared by every account of the computer, so while ZestSSH is closed a program of another account could listen on the port; it has no hash to answer with, and the port in the proof keeps it from passing the question on to ZestSSH on another port. A program that does not prove it (an older ZestSSH too) and a ZestSSH that does not know the token each have their own answer.
- It connects only to 127.0.0.1 on that port, never anywhere else. It keeps nothing on disk. Its log is stderr (Claude Desktop's MCP log) and never holds the token.
- When ZestSSH does not answer (not running, AI apps off, not Squeezed, another port), `tools/list` still gives the tools (the list ZestSSH gave last, or `server/tools.json`), and every call answers with what to do, as a tool error the model reads. A refused token, a missing token and a port out of range each have their own answer.
- After a failure it looks again (2 s, doubling, up to 30 s). When ZestSSH answers with tools other than those the AI app was given (another version of ZestSSH), it sends `notifications/tools/list_changed`.
- A call the AI app gives up on (`notifications/cancelled`) is passed on, so ZestSSH takes back the question it put to the person. When the AI app closes stdin while a call waits for the person, the bridge takes that question back too, then exits.

`server/tools.json` is written from the app: `test/features/mcp/mcp_bridge_tools_test.dart` fails when it differs from the tools the server gives, and writes it again with `ZEST_WRITE_MCPB_TOOLS=true`:

```
flutter test --no-pub test/features/mcp/mcp_bridge_tools_test.dart                              # check
ZEST_WRITE_MCPB_TOOLS=true flutter test --no-pub test/features/mcp/mcp_bridge_tools_test.dart   # write
```

## Build

From this folder, once: `npm install` (the official `@anthropic-ai/mcpb` CLI and the MCP SDKs for the test, pinned, installed here only). Then:

```
node build.mjs           # brings manifest.json's tools and plugin/'s copies up to date, validates, packs
node build.mjs --check   # changes nothing; fails where something is out of date
```

The bundle is `dist/zestssh-<version>.mcpb` (not committed). It is not signed; `npx mcpb sign dist/zestssh-<version>.mcpb --cert <cert.pem> --key <key.pem>` signs it with a code signing certificate.

To release a new version of the bridge: raise `version` in `bundle/manifest.json`, `plugin/.claude-plugin/plugin.json` and `BRIDGE_VERSION` in `bundle/server/index.js` (the build refuses when they differ), then build.

## Test

From the app's root, with `npm install` done here:

```
flutter test --no-pub tool/mcpb/test/bridge_harness_test.dart
```

It runs the app's MCP server as Settings runs it (an in-memory database with made-up hosts) and starts the bridge over stdio from the official TypeScript SDK's client (1.x, and the 2.x client in its default, auto and 2026-07-28 modes): initialize, tools/list with the hints, read-only calls (`list_hosts`, `list_sessions`), a wrong argument, an unknown tool, a call given up on (the question taken back), ZestSSH stopped (calls say so, tools still listed) and started again (the same bridge carries on), the AI app closing during a question, a wrong token, no token, a pasted header, a port out of range; then a bridge started before any server, which finds a server that starts later and says the tool list changed. The report is `build/mcpb_bridge/report.json`.

The proof alone, with nothing installed (Node's own test runner):

```
node --test tool/mcpb/test/bridge_proof_test.mjs
```

It starts the bridge against a program that is not ZestSSH, one that makes up a proof, one that passes the question on to ZestSSH on another port (none is given the token) and one that answers as ZestSSH does (given the token, and served). The app's side is in `test/features/mcp/mcp_server_test.dart`, which also runs this bridge against the app's real server where Node is installed.

To check the plugin's files: `claude plugin validate ./plugin` (Claude Code).

## Install it by hand

- Claude Desktop: double-click `dist/zestssh-<version>.mcpb` (or Settings > Extensions > Advanced settings > Install Extension), then paste the token from ZestSSH's Settings > AI apps.
- Claude Code: `claude --plugin-dir ./plugin` for a try; Claude asks for the token.
