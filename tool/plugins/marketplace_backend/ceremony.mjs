#!/usr/bin/env node
// ZestSSH 6.0 Offline Plugin Root Key & Official Package Signing Ceremony CLI.
//
// Zero external dependencies (Node.js built-in node:crypto, node:fs, node:path).
// Security invariants:
// - Refuses to run unless --out <dir> is provided AND outside any git repository.
// - Never prints any private key material to stdout or stderr.
// - Writes offline root key with 0600 permissions so it stays offline in the owner's vault.
// - Produces byte-for-byte compatible certs, .zestplugin ZIP, catalog.json, and blocklist.json
//   for ZestSSH's PluginPackageVerifier, PluginBlocklistStore, and Cloudflare Worker.

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const PLUGIN_SIGNATURE_DOMAIN = 'zestssh-plugin-v1';
const BLOCKLIST_SIGNATURE_DOMAIN = 'zestssh-blocklist-v1';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..', '..', '..');

function parseArgs(argv) {
  let outDir = null;
  let pluginDir = path.join(REPO_ROOT, 'tool', 'plugins', 'official', 'ssh-access-auditor');
  let validDays = 365;
  let blocklistDays = 30;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--out' && i + 1 < argv.length) {
      outDir = argv[++i];
    } else if (a === '--plugin-dir' && i + 1 < argv.length) {
      pluginDir = argv[++i];
    } else if (a === '--valid-days' && i + 1 < argv.length) {
      validDays = Number(argv[++i]);
    } else if (a === '--blocklist-days' && i + 1 < argv.length) {
      blocklistDays = Number(argv[++i]);
    } else if (a === '--help' || a === '-h') {
      console.log(
        'Usage: node tool/plugins/marketplace_backend/ceremony.mjs --out <external-dir> [--plugin-dir <dir>] [--valid-days 365] [--blocklist-days 30]',
      );
      process.exit(0);
    }
  }
  return { outDir, pluginDir, validDays, blocklistDays };
}

function isInsideGitRepo(targetDir) {
  const resolvedTarget = path.resolve(targetDir);
  const resolvedRepo = path.resolve(REPO_ROOT);
  const rel = path.relative(resolvedRepo, resolvedTarget);
  if (rel === '' || (!rel.startsWith('..') && !path.isAbsolute(rel))) {
    return true;
  }
  let cur = resolvedTarget;
  while (true) {
    if (fs.existsSync(path.join(cur, '.git'))) {
      return true;
    }
    const parent = path.dirname(cur);
    if (parent === cur) break;
    cur = parent;
  }
  return false;
}

function rawEd25519PublicKeyB64(publicKey) {
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const raw = spki.subarray(spki.length - 32);
  if (raw.length !== 32) {
    throw new Error('Unexpected Ed25519 SPKI length');
  }
  return raw.toString('base64');
}

function pkcs8DerB64(privateKey) {
  return privateKey.export({ type: 'pkcs8', format: 'der' }).toString('base64');
}

function pkcs8Pem(privateKey) {
  return privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
}

function signEd25519B64(messageUtf8OrBuf, privateKey) {
  const buf = typeof messageUtf8OrBuf === 'string' ? Buffer.from(messageUtf8OrBuf, 'utf8') : messageUtf8OrBuf;
  return crypto.sign(null, buf, privateKey).toString('base64');
}

function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

function createOperationalCert({ keyId, role, publicKeyB64, expiresAtIso, rootPrivateKey }) {
  const canonical = `${PLUGIN_SIGNATURE_DOMAIN}:keycert\n${keyId}\n${role}\n${publicKeyB64}\n${expiresAtIso}\n`;
  const rootSignature = signEd25519B64(canonical, rootPrivateKey);
  return {
    keyId,
    role,
    publicKey: publicKeyB64,
    expiresAt: expiresAtIso,
    rootSignature,
  };
}

const CRC32_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    t[i] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    crc = CRC32_TABLE[(crc ^ buf[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function buildStoredZip(filesMap) {
  const names = Object.keys(filesMap).sort();
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const name of names) {
    const nameBytes = Buffer.from(name, 'utf8');
    const data = filesMap[name];
    const crc = crc32(data);

    const lh = Buffer.alloc(30 + nameBytes.length);
    lh.writeUInt32LE(0x04034b50, 0);
    lh.writeUInt16LE(20, 4);
    lh.writeUInt16LE(0x0800, 6); // UTF-8 filename flag
    lh.writeUInt16LE(0, 8); // store (method 0)
    lh.writeUInt32LE(crc, 14);
    lh.writeUInt32LE(data.length, 18);
    lh.writeUInt32LE(data.length, 22);
    lh.writeUInt16LE(nameBytes.length, 26);
    lh.writeUInt16LE(0, 28);
    nameBytes.copy(lh, 30);

    localParts.push(lh, data);

    const ch = Buffer.alloc(46 + nameBytes.length);
    ch.writeUInt32LE(0x02014b50, 0);
    ch.writeUInt16LE(20, 4);
    ch.writeUInt16LE(20, 6);
    ch.writeUInt16LE(0x0800, 8);
    ch.writeUInt16LE(0, 10);
    ch.writeUInt32LE(crc, 16);
    ch.writeUInt32LE(data.length, 20);
    ch.writeUInt32LE(data.length, 24);
    ch.writeUInt16LE(nameBytes.length, 28);
    ch.writeUInt16LE(0, 30);
    ch.writeUInt16LE(0, 32);
    ch.writeUInt32LE(offset, 42);
    nameBytes.copy(ch, 46);
    centralParts.push(ch);

    offset += lh.length + data.length;
  }

  const cdStart = offset;
  const cdSize = centralParts.reduce((s, b) => s + b.length, 0);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(names.length, 8);
  eocd.writeUInt16LE(names.length, 10);
  eocd.writeUInt32LE(cdSize, 12);
  eocd.writeUInt32LE(cdStart, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, ...centralParts, eocd]);
}

function collectPluginFiles(dir, prefix = '') {
  const out = {};
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const full = path.join(dir, entry.name);
    const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
    if (entry.isDirectory()) {
      Object.assign(out, collectPluginFiles(full, rel));
    } else if (entry.isFile() && rel !== 'SIGNATURE') {
      out[rel] = fs.readFileSync(full);
    }
  }
  return out;
}

function main() {
  const { outDir, pluginDir, validDays, blocklistDays } = parseArgs(process.argv.slice(2));
  if (!outDir || !outDir.trim()) {
    console.error('Error: --out <external-directory> is required.');
    process.exit(2);
  }
  if (isInsideGitRepo(outDir)) {
    console.error('Refused: --out must point OUTSIDE any git repository so private keys can never be committed.');
    process.exit(3);
  }
  if (!fs.existsSync(path.join(pluginDir, 'manifest.json'))) {
    console.error(`Error: manifest.json not found in ${pluginDir}`);
    process.exit(4);
  }

  const resolvedOut = path.resolve(outDir);
  const r2Dir = path.join(resolvedOut, 'r2-upload');
  fs.mkdirSync(r2Dir, { recursive: true, mode: 0o700 });

  const now = new Date();
  const certExpiresAt = new Date(now.getTime() + validDays * 86400 * 1000).toISOString();
  const blocklistIssuedAt = now.toISOString();
  const blocklistExpiresAt = new Date(now.getTime() + blocklistDays * 86400 * 1000).toISOString();

  // 1. Generate offline Root, operational Marketplace Review, and Official Publisher Ed25519 keys.
  const root = crypto.generateKeyPairSync('ed25519');
  const mkt = crypto.generateKeyPairSync('ed25519');
  const officialPub = crypto.generateKeyPairSync('ed25519');

  const rootPubB64 = rawEd25519PublicKeyB64(root.publicKey);
  const mktPubB64 = rawEd25519PublicKeyB64(mkt.publicKey);
  const officialPubB64 = rawEd25519PublicKeyB64(officialPub.publicKey);

  const stamp = now.toISOString().slice(0, 10).replace(/-/g, '');
  const mktKeyId = `mkt-review-${stamp}`;
  const officialKeyId = `affluentlabs-official-${stamp}`;

  const marketplaceCert = createOperationalCert({
    keyId: mktKeyId,
    role: 'marketplace_review',
    publicKeyB64: mktPubB64,
    expiresAtIso: certExpiresAt,
    rootPrivateKey: root.privateKey,
  });

  const officialPublisherCert = createOperationalCert({
    keyId: officialKeyId,
    role: 'official_publisher',
    publicKeyB64: officialPubB64,
    expiresAtIso: certExpiresAt,
    rootPrivateKey: root.privateKey,
  });

  // 2. Write private keys to external directory only (0600 permissions, never printed).
  fs.writeFileSync(path.join(resolvedOut, 'root-private-pkcs8.pem'), pkcs8Pem(root.privateKey), { mode: 0o600 });
  fs.writeFileSync(path.join(resolvedOut, 'root-public-key.b64'), `${rootPubB64}\n`, { mode: 0o644 });
  fs.writeFileSync(path.join(resolvedOut, 'marketplace-signing-key-pkcs8.b64'), `${pkcs8DerB64(mkt.privateKey)}\n`, {
    mode: 0o600,
  });
  fs.writeFileSync(path.join(resolvedOut, 'marketplace-cert.json'), `${JSON.stringify(marketplaceCert, null, 2)}\n`, {
    mode: 0o644,
  });
  fs.writeFileSync(
    path.join(resolvedOut, 'official-publisher-private-pkcs8.pem'),
    pkcs8Pem(officialPub.privateKey),
    { mode: 0o600 },
  );
  fs.writeFileSync(
    path.join(resolvedOut, 'official-publisher-cert.json'),
    `${JSON.stringify(officialPublisherCert, null, 2)}\n`,
    { mode: 0o644 },
  );

  // 3. Package and dual-sign the official plugin (SSH Access Auditor).
  const files = collectPluginFiles(pluginDir);
  const manifest = JSON.parse(files['manifest.json'].toString('utf8'));
  const memberNames = Object.keys(files).sort();
  let memberTable = '';
  for (const name of memberNames) {
    const data = files[name];
    memberTable += `${name}\t${data.length}\t${sha256Hex(data)}\n`;
  }
  const packageDigest = sha256Hex(Buffer.from(memberTable, 'utf8'));

  const publisherId = 'affluentlabs';
  const publisherPayload = `${PLUGIN_SIGNATURE_DOMAIN}\npublisher\n${manifest.id}\n${publisherId}\n${officialKeyId}\n${manifest.version}\n${memberTable}`;
  const publisherSignature = signEd25519B64(publisherPayload, officialPub.privateKey);

  const reviewTier = 'official';
  const mktPayload = `${PLUGIN_SIGNATURE_DOMAIN}\nmarketplace_review\n${manifest.id}\n${publisherId}\n${officialKeyId}\n${manifest.version}\n${reviewTier}\n${packageDigest}\n`;
  const marketplaceSignature = signEd25519B64(mktPayload, mkt.privateKey);

  const sigEnvelope = {
    publisherId,
    publisherKeyId: officialKeyId,
    publisherPublicKey: officialPubB64,
    publisherRole: 'publisher',
    publisherSignature,
    marketplaceRole: 'marketplace_review',
    marketplaceCert,
    marketplaceSignature,
    reviewTier,
    officialPublisherCert,
  };

  const zipFiles = {
    ...files,
    SIGNATURE: Buffer.from(JSON.stringify(sigEnvelope, null, 2), 'utf8'),
  };
  const zipBytes = buildStoredZip(zipFiles);

  const pkgOutDir = path.join(r2Dir, 'packages', manifest.id);
  fs.mkdirSync(pkgOutDir, { recursive: true });
  const pkgPath = path.join(pkgOutDir, `${manifest.version}.zestplugin`);
  fs.writeFileSync(pkgPath, zipBytes);

  // 4. Write initial catalog.json for R2.
  const catalog = {
    listings: [
      {
        id: manifest.id,
        name: manifest.name,
        version: manifest.version,
        publisherId,
        author: manifest.author,
        description: manifest.description,
        trustTier: 'official',
        packageDigestSha256: packageDigest,
        category: 'Security',
        permissions: (manifest.permissions || []).map((p) => p.name),
        domains: manifest.domains || [],
        aggregateDownloads: 0,
      },
    ],
  };
  fs.writeFileSync(path.join(r2Dir, 'catalog.json'), `${JSON.stringify(catalog, null, 2)}\n`);

  // 5. Write baseline seq=1 root-signed blocklist.json matching PluginBlocklist.canonicalPayload().
  const blocklistCanonicalObj = {
    domain: BLOCKLIST_SIGNATURE_DOMAIN,
    seq: 1,
    issuedAt: blocklistIssuedAt,
    expiresAt: blocklistExpiresAt,
    revokedKeyIds: [],
    blockedPluginIds: [],
    blockedDigests: [],
    reasons: {},
  };
  const blocklistSig = signEd25519B64(JSON.stringify(blocklistCanonicalObj), root.privateKey);
  const blocklist = {
    seq: 1,
    issuedAt: blocklistIssuedAt,
    expiresAt: blocklistExpiresAt,
    revokedKeyIds: [],
    blockedPluginIds: [],
    blockedDigests: [],
    reasons: {},
    signature: blocklistSig,
  };
  fs.writeFileSync(path.join(r2Dir, 'blocklist.json'), `${JSON.stringify(blocklist, null, 2)}\n`);

  // Public-only summary (never prints private keys).
  console.log(`Ceremony complete. Artifacts written to: ${resolvedOut}`);
  console.log(`ZEST_PLUGIN_ROOT_PUBKEY_B64=${rootPubB64}`);
  console.log(`Marketplace keyId: ${mktKeyId} (expires ${certExpiresAt})`);
  console.log(`Official publisher keyId: ${officialKeyId} (expires ${certExpiresAt})`);
  console.log(`Signed official plugin: ${pkgPath} (sha256=${packageDigest})`);
  console.log(`R2 upload folder ready: ${r2Dir}`);
  console.log('Store root-private-pkcs8.pem and official-publisher-private-pkcs8.pem offline only.');
}

main();
