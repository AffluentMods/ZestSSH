// Builds ZestSSH's Claude Desktop extension (dist/zestssh-<version>.mcpb) from bundle/, and keeps
// the Claude plugin (plugin/) the same bridge.
//
//   node build.mjs          bring the copies up to date, validate, pack
//   node build.mjs --check  change nothing: fail where a copy is out of date (for CI and review)
//
// What it does:
// 1. manifest.json's tools: the names and descriptions in bundle/server/tools.json (itself written
//    from the app by test/features/mcp/mcp_bridge_tools_test.dart).
// 2. plugin/: the same server/index.js, server/tools.json and icon.png as bundle/.
// 3. The versions of manifest.json, plugin.json and the bridge (BRIDGE_VERSION) agree.
// 4. mcpb validate, then mcpb pack into dist/, then mcpb info of the result.

import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const check = process.argv.includes('--check');
const bundle = join(here, 'bundle');
const plugin = join(here, 'plugin');
const problems = [];

const read = (p) => readFileSync(p);
const readText = (p) => readFileSync(p, 'utf8').replace(/\r\n/g, '\n');

/// Writes [text] to [path] where it differs (with --check: notes that it differs).
function keep(path, text, why) {
  const now = existsSync(path) ? readText(path) : null;
  if (now === text) return;
  if (check) {
    problems.push(`${path} is out of date (${why})`);
  } else {
    writeFileSync(path, text);
    console.log(`updated ${path} (${why})`);
  }
}

function keepCopy(from, to) {
  if (existsSync(to) && read(from).equals(read(to))) return;
  if (check) {
    problems.push(`${to} differs from ${from}`);
  } else {
    copyFileSync(from, to);
    console.log(`copied ${from} to ${to}`);
  }
}

// 1. The manifest's tools.
const toolsJson = JSON.parse(readText(join(bundle, 'server', 'tools.json')));
const manifestPath = join(bundle, 'manifest.json');
const manifest = JSON.parse(readText(manifestPath));
manifest.tools = toolsJson.tools.map((t) => ({ name: t.name, description: t.description }));
keep(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, "the app's tool list");

// 2. The plugin's copies.
mkdirSync(join(plugin, 'server'), { recursive: true });
for (const f of ['server/index.js', 'server/tools.json', 'icon.png']) keepCopy(join(bundle, f), join(plugin, f));

// 3. One version.
const pluginJson = JSON.parse(readText(join(plugin, '.claude-plugin', 'plugin.json')));
const bridgeVersion = /const BRIDGE_VERSION = '([^']+)'/.exec(readText(join(bundle, 'server', 'index.js')))?.[1];
if (manifest.version !== pluginJson.version || manifest.version !== bridgeVersion) {
  problems.push(
    `versions differ: manifest.json ${manifest.version}, plugin.json ${pluginJson.version}, ` +
      `server/index.js ${bridgeVersion}`,
  );
}

if (problems.length) {
  for (const p of problems) console.error(`problem: ${p}`);
  console.error(check ? 'Run node build.mjs to bring the copies up to date.' : 'Not packed.');
  process.exit(1);
}

// 4. Validate and pack with the official CLI (installed here by npm install).
const cli = join(here, 'node_modules', '@anthropic-ai', 'mcpb', 'dist', 'cli', 'cli.js');
if (!existsSync(cli)) {
  console.error('The mcpb CLI is not installed: run npm install in tool/mcpb first.');
  process.exit(1);
}
const mcpb = (...args) => execFileSync(process.execPath, [cli, ...args], { stdio: 'inherit', cwd: here });

mcpb('validate', manifestPath);
if (check) {
  console.log('Up to date and valid.');
  process.exit(0);
}
const dist = join(here, 'dist');
mkdirSync(dist, { recursive: true });
const out = join(dist, `zestssh-${manifest.version}.mcpb`);
rmSync(out, { force: true });
mcpb('pack', bundle, out);
mcpb('info', out);
console.log(`\nPacked: ${out}`);
