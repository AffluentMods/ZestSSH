#!/usr/bin/env node
// Signs the plugin marketplace's files with the keys that exist: the official plugins that are new or have a new
// version, the catalog, and the next blocklist. Run it for every change after the first ceremony (ceremony.mjs).
//
//   node tool/plugins/marketplace_backend/sign.mjs --keys <folder with the two .pem files> --out <new folder>
//     [--block <plugin id>="<why, shown in the app>"]      stops every version of a plugin
//     [--block-digest <sha256>="<why>"]                    stops one version
//     [--revoke-key <key id>="<why>"]                      stops everything a key signed
//     [--unblock <any of the above>]
//     [--live <url or folder>]                             what is published now (default https://plugins.zestssh.com)
//     [--valid-days 1095] [--blocklist-days 365]
//
// - Reads root-private-pkcs8.pem and official-publisher-private-pkcs8.pem from --keys, writes no private key, prints
//   none, and refuses an --out inside a git repository.
// - The root key must be the one that signed the blocklist published now: a wrong key stops here, not in every app.
// - What the blocklist holds is carried over, its number goes up by one.
// - A published version is never signed again with other contents: change the version in manifest.json.
// - The marketplace key that attests the packages is made for this run, certified by the root key and thrown away.

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {
  REPO_ROOT,
  blocklistCanonical,
  catalogListing,
  collectPluginFiles,
  createOperationalCert,
  isInsideGitRepo,
  isRootCert,
  memberTableOf,
  rawEd25519PublicKeyB64,
  signBlocklist,
  signOfficialPackage,
} from './signing.mjs';

const OFFICIAL_DIR = path.join(REPO_ROOT, 'tool', 'plugins', 'official');
const AUDITOR = 'com.affluentlabs.ssh-access-auditor';
const BUCKET = 'zestssh-plugins-catalog';

function stop(message, code = 1) {
  console.error(message);
  process.exit(code);
}

function parseArgs(argv) {
  const o = { live: 'https://plugins.zestssh.com', validDays: 1095, blocklistDays: 365, block: {}, digest: {}, revoke: {}, unblock: [] };
  const pair = (s, what) => {
    const i = s.indexOf('=');
    if (i < 1 || !s.slice(i + 1).trim()) stop(`${what} needs a reason: <id>="<why>"`, 2);
    return [s.slice(0, i).trim(), s.slice(i + 1).trim()];
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const v = argv[i + 1];
    if (a === '--help' || a === '-h') {
      console.log('See the top of this file: --keys <folder> --out <new folder> [--block id="why"] [--block-digest sha="why"] [--revoke-key id="why"] [--unblock id]');
      process.exit(0);
    }
    if (v === undefined) stop(`${a} needs a value.`, 2);
    if (a === '--keys') o.keys = v;
    else if (a === '--out') o.out = v;
    else if (a === '--live') o.live = v;
    else if (a === '--official-dir') o.officialDir = v;
    else if (a === '--valid-days') o.validDays = Number(v);
    else if (a === '--blocklist-days') o.blocklistDays = Number(v);
    else if (a === '--block') { const [k, why] = pair(v, a); o.block[k] = why; }
    else if (a === '--block-digest') { const [k, why] = pair(v, a); o.digest[k.toLowerCase()] = why; }
    else if (a === '--revoke-key') { const [k, why] = pair(v, a); o.revoke[k] = why; }
    else if (a === '--unblock') o.unblock.push(v);
    else stop(`Unknown option ${a}.`, 2);
    i++;
  }
  if (!o.keys || !o.out) stop('Needs --keys <folder with the two .pem files> and --out <new folder>.', 2);
  if (!(o.validDays > 0) || !(o.blocklistDays > 0)) stop('The days must be above 0.', 2);
  return o;
}

function readKey(dir, name) {
  const file = path.join(dir, name);
  if (!fs.existsSync(file)) stop(`Not found: ${file}`, 4);
  let key;
  try {
    key = crypto.createPrivateKey(fs.readFileSync(file));
  } catch {
    stop(`${name} is not a private key this can read.`, 4);
  }
  if (key.asymmetricKeyType !== 'ed25519') stop(`${name} is not an Ed25519 key.`, 4);
  return key;
}

/// A file of the marketplace as it is published: over https, or from a folder laid out like the bucket.
async function live(base, rel) {
  if (/^https?:/.test(base)) {
    const res = await fetch(`${base.replace(/\/$/, '')}/v1/${rel}`);
    if (res.status === 404) return null;
    if (!res.ok) stop(`${base} answered ${res.status} for ${rel}. Nothing was signed.`);
    return Buffer.from(await res.arrayBuffer());
  }
  const file = path.join(base, rel);
  return fs.existsSync(file) ? fs.readFileSync(file) : null;
}

/// The SIGNATURE of a package made by signing.mjs (stored, not compressed).
function signatureOf(zip) {
  let at = 0;
  while (at + 30 <= zip.length && zip.readUInt32LE(at) === 0x04034b50) {
    const size = zip.readUInt32LE(at + 18);
    const nameLength = zip.readUInt16LE(at + 26);
    const start = at + 30 + nameLength + zip.readUInt16LE(at + 28);
    if (zip.toString('utf8', at + 30, at + 30 + nameLength) === 'SIGNATURE') return JSON.parse(zip.toString('utf8', start, start + size));
    at = start + size;
  }
  return null;
}

async function main() {
  const o = parseArgs(process.argv.slice(2));
  if (isInsideGitRepo(o.out)) stop('Refused: --out must be outside any git repository.', 3);
  if (fs.existsSync(o.out) && fs.readdirSync(o.out).length > 0) stop(`${o.out} is not empty.`, 3);
  const root = readKey(o.keys, 'root-private-pkcs8.pem');
  const official = readKey(o.keys, 'official-publisher-private-pkcs8.pem');
  const rootPublic = crypto.createPublicKey(root);
  const officialPublicB64 = rawEd25519PublicKeyB64(crypto.createPublicKey(official));

  // What is published now, and that these are its keys.
  const listRaw = await live(o.live, 'blocklist.json');
  const catalogRaw = await live(o.live, 'catalog.json');
  if (!listRaw || !catalogRaw) stop(`No blocklist or catalog at ${o.live}. Nothing was signed.`);
  const current = JSON.parse(listRaw.toString('utf8'));
  const catalog = JSON.parse(catalogRaw.toString('utf8'));
  if (!crypto.verify(null, Buffer.from(blocklistCanonical(current), 'utf8'), rootPublic, Buffer.from(current.signature, 'base64'))) {
    stop('This root key did not sign the blocklist that is published. Released apps trust only the key that did. Nothing was signed.', 6);
  }
  const auditor = catalog.listings.find((l) => l.id === AUDITOR);
  const auditorZip = auditor && (await live(o.live, `packages/${AUDITOR}/${auditor.version}.zestplugin`));
  const envelope = auditorZip && signatureOf(auditorZip);
  if (!envelope) stop('Could not read the published SSH Access Auditor, which names the publisher key. Nothing was signed.');
  if (envelope.publisherPublicKey !== officialPublicB64) stop('This official publisher key is not the one that is published. Nothing was signed.', 6);
  const known = envelope.officialPublisherCert;
  if (!known || known.role !== 'official_publisher' || known.publicKey !== officialPublicB64 || !isRootCert(known, rootPublic)) {
    stop('The certificate in the published SSH Access Auditor is not one this root key made. Nothing was signed.', 6);
  }
  const officialKeyId = known.keyId;

  const now = new Date();
  const until = (days) => new Date(now.getTime() + days * 86400 * 1000).toISOString();
  const marketplace = crypto.generateKeyPairSync('ed25519');
  const marketplaceCert = createOperationalCert({
    keyId: `mkt-review-${now.toISOString().slice(0, 10).replace(/-/g, '')}-${crypto.randomBytes(3).toString('hex')}`,
    role: 'marketplace_review',
    publicKeyB64: rawEd25519PublicKeyB64(marketplace.publicKey),
    expiresAtIso: until(o.validDays),
    rootPrivateKey: root,
  });
  const officialPublisherCert = createOperationalCert({
    keyId: officialKeyId,
    role: 'official_publisher',
    publicKeyB64: officialPublicB64,
    expiresAtIso: until(o.validDays),
    rootPrivateKey: root,
  });

  // The official plugins: the new and the changed.
  const officialDir = o.officialDir || OFFICIAL_DIR;
  const categories = JSON.parse(fs.readFileSync(path.join(officialDir, 'categories.json'), 'utf8'));
  const packages = [];
  const byId = new Map(catalog.listings.map((l) => [l.id, l]));
  const say = [];
  for (const name of fs.readdirSync(officialDir).sort()) {
    const dir = path.join(officialDir, name);
    if (!fs.existsSync(path.join(dir, 'manifest.json'))) continue;
    const files = collectPluginFiles(dir);
    // The same bytes on every computer: git may have checked text out with CRLF.
    for (const f of Object.keys(files)) files[f] = Buffer.from(files[f].toString('utf8').replace(/\r\n/g, '\n'), 'utf8');
    const manifest = JSON.parse(files['manifest.json'].toString('utf8'));
    const category = categories[manifest.id];
    if (!category) stop(`${manifest.id} has no category in categories.json.`, 2);
    const digest = memberTableOf(files).packageDigest;
    const published = byId.get(manifest.id);
    if (published && published.version === manifest.version) {
      if (published.packageDigestSha256 !== digest) {
        // The first version was signed from a CRLF checkout: the same text is the same version.
        const crlf = Object.fromEntries(Object.entries(files).map(([k, v]) => [k, Buffer.from(v.toString('utf8').replace(/\n/g, '\r\n'), 'utf8')]));
        if (memberTableOf(crlf).packageDigest !== published.packageDigestSha256) {
          stop(`${manifest.id} ${manifest.version} is published with other contents. Raise the version in its manifest.json. Nothing was written.`, 7);
        }
      }
      say.push(`unchanged  ${manifest.id} ${manifest.version}`);
      continue;
    }
    const signed = signOfficialPackage({
      files,
      officialKeyId,
      officialPrivateKey: official,
      officialPublisherCert,
      marketplacePrivateKey: marketplace.privateKey,
      marketplaceCert,
    });
    packages.push(signed);
    byId.set(manifest.id, catalogListing(signed.manifest, signed.packageDigest, category));
    say.push(`${published ? `${published.version} -> ` : 'new        '}${manifest.id} ${manifest.version}`);
  }

  // The next blocklist: what is on it stays, unless taken off by name.
  const keep = (list, added) => [...new Set([...list, ...Object.keys(added)])].filter((k) => !o.unblock.includes(k));
  const reasons = { ...current.reasons, ...o.block, ...o.digest, ...o.revoke };
  for (const k of o.unblock) delete reasons[k];
  const blocklist = signBlocklist({
    seq: current.seq + 1,
    issuedAt: now.toISOString(),
    expiresAt: until(o.blocklistDays),
    revokedKeyIds: keep(current.revokedKeyIds, o.revoke),
    blockedPluginIds: keep(current.blockedPluginIds, o.block),
    blockedDigests: keep(current.blockedDigests, o.digest),
    reasons,
    rootPrivateKey: root,
  });

  const out = path.resolve(o.out);
  const upload = [];
  const write = (rel, bytes) => {
    const file = path.join(out, ...rel.split('/'));
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, bytes);
    upload.push(rel);
  };
  // Packages first: the catalog must never name one that is not there yet.
  for (const s of packages) write(`packages/${s.manifest.id}/${s.manifest.version}.zestplugin`, s.zipBytes);
  write('blocklist.json', `${JSON.stringify(blocklist, null, 2)}\n`);
  write('catalog.json', `${JSON.stringify({ listings: [...byId.values()] }, null, 2)}\n`);

  for (const line of say) console.log(line);
  console.log(`blocklist  number ${blocklist.seq}, until ${blocklist.expiresAt.slice(0, 10)}, on it: ${[...blocklist.blockedPluginIds, ...blocklist.blockedDigests, ...blocklist.revokedKeyIds].join(', ') || 'nothing'}`);
  console.log(`certificates until ${marketplaceCert.expiresAt.slice(0, 10)}`);
  console.log(`\nWritten to ${out}. To publish, in this order:`);
  for (const rel of upload) console.log(`npx wrangler r2 object put ${BUCKET}/${rel} --file "${path.join(out, ...rel.split('/'))}" --remote`);
}

await main();
