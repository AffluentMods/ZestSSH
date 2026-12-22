// What ceremony.mjs (new keys, once) and sign.mjs (every signing after that) share: the formats
// the app's PluginPackageVerifier and PluginBlocklistStore check. No dependencies.

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const PLUGIN_SIGNATURE_DOMAIN = 'zestssh-plugin-v1';
export const BLOCKLIST_SIGNATURE_DOMAIN = 'zestssh-blocklist-v1';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
export const REPO_ROOT = path.resolve(__dirname, '..', '..', '..');

export function isInsideGitRepo(targetDir) {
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

export function rawEd25519PublicKeyB64(publicKey) {
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const raw = spki.subarray(spki.length - 32);
  if (raw.length !== 32) {
    throw new Error('Unexpected Ed25519 SPKI length');
  }
  return raw.toString('base64');
}

export function pkcs8DerB64(privateKey) {
  return privateKey.export({ type: 'pkcs8', format: 'der' }).toString('base64');
}

export function pkcs8Pem(privateKey) {
  return privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
}

export function signEd25519B64(messageUtf8OrBuf, privateKey) {
  const buf = typeof messageUtf8OrBuf === 'string' ? Buffer.from(messageUtf8OrBuf, 'utf8') : messageUtf8OrBuf;
  return crypto.sign(null, buf, privateKey).toString('base64');
}

export function sha256Hex(buf) {
  return crypto.createHash('sha256').update(buf).digest('hex');
}

export function createOperationalCert({ keyId, role, publicKeyB64, expiresAtIso, rootPrivateKey }) {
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

/// Whether [cert] is one the root key made.
export function isRootCert(cert, rootPublicKey) {
  const canonical = `${PLUGIN_SIGNATURE_DOMAIN}:keycert\n${cert.keyId}\n${cert.role}\n${cert.publicKey}\n${cert.expiresAt}\n`;
  return crypto.verify(null, Buffer.from(canonical, 'utf8'), rootPublicKey, Buffer.from(cert.rootSignature, 'base64'));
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

export function crc32(buf) {
  let crc = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    crc = CRC32_TABLE[(crc ^ buf[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

export function buildStoredZip(filesMap) {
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

export function collectPluginFiles(dir, prefix = '') {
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

/// The table every signature of a package is made over, and its digest.
export function memberTableOf(files) {
  let table = '';
  for (const name of Object.keys(files).sort()) {
    table += `${name}\t${files[name].length}\t${sha256Hex(files[name])}\n`;
  }
  return { memberTable: table, packageDigest: sha256Hex(Buffer.from(table, 'utf8')) };
}

/// Signs one official plugin's files: the publisher's signature, the marketplace's
/// attestation and both certificates, in a .zestplugin archive.
export function signOfficialPackage({ files, officialKeyId, officialPrivateKey, officialPublisherCert, marketplacePrivateKey, marketplaceCert }) {
  const manifest = JSON.parse(files['manifest.json'].toString('utf8'));
  const { memberTable, packageDigest } = memberTableOf(files);
  const publisherId = 'affluentlabs';
  const reviewTier = 'official';
  const envelope = {
    publisherId,
    publisherKeyId: officialKeyId,
    publisherPublicKey: officialPublisherCert.publicKey,
    publisherRole: 'publisher',
    publisherSignature: signEd25519B64(
      `${PLUGIN_SIGNATURE_DOMAIN}\npublisher\n${manifest.id}\n${publisherId}\n${officialKeyId}\n${manifest.version}\n${memberTable}`,
      officialPrivateKey,
    ),
    marketplaceRole: 'marketplace_review',
    marketplaceCert,
    marketplaceSignature: signEd25519B64(
      `${PLUGIN_SIGNATURE_DOMAIN}\nmarketplace_review\n${manifest.id}\n${publisherId}\n${officialKeyId}\n${manifest.version}\n${reviewTier}\n${packageDigest}\n`,
      marketplacePrivateKey,
    ),
    reviewTier,
    officialPublisherCert,
  };
  const zipBytes = buildStoredZip({ ...files, SIGNATURE: Buffer.from(JSON.stringify(envelope, null, 2), 'utf8') });
  return { manifest, packageDigest, zipBytes };
}

/// A plugin's line in the catalog.
export function catalogListing(manifest, packageDigest, category) {
  return {
    id: manifest.id,
    name: manifest.name,
    version: manifest.version,
    publisherId: 'affluentlabs',
    author: manifest.author,
    description: manifest.description,
    trustTier: 'official',
    packageDigestSha256: packageDigest,
    category,
    permissions: (manifest.permissions || []).map((p) => p.name),
    domains: manifest.domains || [],
    aggregateDownloads: 0,
  };
}

/// The signed blocklist, its fields in the order the app signs them in.
export function signBlocklist({ seq, issuedAt, expiresAt, revokedKeyIds, blockedPluginIds, blockedDigests, reasons, rootPrivateKey }) {
  const body = {
    seq,
    issuedAt,
    expiresAt,
    revokedKeyIds: [...revokedKeyIds].sort(),
    blockedPluginIds: [...blockedPluginIds].sort(),
    blockedDigests: [...blockedDigests].sort(),
    reasons: Object.fromEntries(Object.keys(reasons).sort().map((k) => [k, reasons[k]])),
  };
  const signature = signEd25519B64(JSON.stringify({ domain: BLOCKLIST_SIGNATURE_DOMAIN, ...body }), rootPrivateKey);
  return { ...body, signature };
}

/// What the root key signed in a blocklist, as signBlocklist wrote it.
export function blocklistCanonical(list) {
  const { signature: _, ...body } = list;
  return JSON.stringify({ domain: BLOCKLIST_SIGNATURE_DOMAIN, ...body });
}
