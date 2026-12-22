// ZestSSH 6.0 Plugin Marketplace Backend (Cloudflare Worker + R2, plan item B7).
// Prepared for owner deployment:
// - Parses uploaded ZIP directly inside the Worker with 4 MB streaming inflate ceiling
// - Computes canonical member table & SHA-256 packageDigest from actual archive members
// - Verifies publisher's Ed25519 signature over publisherSigningPayload before accepting
// - Enforces immutable pluginId -> publisherId ownership across versions
// - Signs canonical marketplace_review attestation with WebCrypto Ed25519 operational key
// - Embeds the signed SIGNATURE into a single canonical .zestplugin ZIP and performs ONE
//   atomic conditional R2 write (onlyIf: { etagDoesNotMatch: '*' }) so no split-brain occurs
// Zero per-user tracking; aggregate download counts only.

const PLUGIN_SIGNATURE_DOMAIN = 'zestssh-plugin-v1';
const MAX_ARCHIVE_BYTES = 4 * 1024 * 1024;
const MAX_ARCHIVE_FILES = 64;

function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function bytesToB64(bytes) {
  let s = '';
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  return btoa(s);
}

function bytesToHex(bytes) {
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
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

function crc32(bytes) {
  let crc = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    crc = CRC32_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

async function inflateRawBounded(slice, maxBytes) {
  const ds = new DecompressionStream('deflate-raw');
  const writer = ds.writable.getWriter();
  writer.write(slice);
  writer.close();
  const reader = ds.readable.getReader();
  const chunks = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel();
      throw new Error('archive_too_large');
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let off = 0;
  for (const c of chunks) {
    out.set(c, off);
    off += c.byteLength;
  }
  return out;
}

async function parseSafeZip(zipBytes) {
  if (zipBytes.byteLength === 0 || zipBytes.byteLength > MAX_ARCHIVE_BYTES) {
    throw new Error('archive_too_large');
  }
  const view = new DataView(zipBytes.buffer, zipBytes.byteOffset, zipBytes.byteLength);
  let eocd = -1;
  const minPos = Math.max(0, zipBytes.byteLength - 65557);
  for (let pos = zipBytes.byteLength - 22; pos >= minPos; pos--) {
    if (view.getUint32(pos, true) === 0x06054b50) {
      const commentLen = view.getUint16(pos + 20, true);
      if (pos + 22 + commentLen === zipBytes.byteLength) {
        eocd = pos;
        break;
      }
    }
  }
  if (eocd < 0) throw new Error('bad_archive');
  const totalEntries = view.getUint16(eocd + 10, true);
  const cdSize = view.getUint32(eocd + 12, true);
  const cdOffset = view.getUint32(eocd + 16, true);
  if (cdOffset + cdSize > eocd || totalEntries > MAX_ARCHIVE_FILES * 2) throw new Error('bad_archive');

  const files = new Map();
  const seenLower = new Set();
  const td = new TextDecoder('utf-8', { fatal: true });
  let totalUncomp = 0;
  let cur = cdOffset;

  for (let i = 0; i < totalEntries; i++) {
    if (cur + 46 > cdOffset + cdSize || view.getUint32(cur, true) !== 0x02014b50) throw new Error('bad_archive');
    const method = view.getUint16(cur + 10, true);
    const expectedCrc = view.getUint32(cur + 16, true);
    const compSize = view.getUint32(cur + 20, true);
    const uncompSize = view.getUint32(cur + 24, true);
    const nameLen = view.getUint16(cur + 28, true);
    const extraLen = view.getUint16(cur + 30, true);
    const commentLen = view.getUint16(cur + 32, true);
    const extAttrs = view.getUint32(cur + 38, true);
    const localOffset = view.getUint32(cur + 42, true);
    const nameBytes = zipBytes.subarray(cur + 46, cur + 46 + nameLen);
    cur += 46 + nameLen + extraLen + commentLen;

    if (((extAttrs >>> 16) & 0xf000) === 0xa000) throw new Error('symlink_rejected');
    const name = td.decode(nameBytes);
    if (name.endsWith('/')) continue;
    // (No control characters: a tab or a line break would make the signed table read as another package's.)
    if (!name || /[\x00-\x1f\x7f]/.test(name) || name.includes('\\') || name.startsWith('/') || /^[A-Za-z]:/.test(name)) {
      throw new Error('bad_path');
    }
    const segs = name.split('/');
    if (segs.some((s) => !s || s === '.' || s === '..')) throw new Error('path_traversal');
    const lower = name.toLowerCase();
    if (files.has(name) || seenLower.has(lower)) throw new Error('case_collision');
    seenLower.add(lower);
    if (files.size >= MAX_ARCHIVE_FILES) throw new Error('too_many_files');
    const budget = MAX_ARCHIVE_BYTES - totalUncomp;
    if (uncompSize > budget) throw new Error('archive_too_large');

    if (localOffset + 30 > zipBytes.byteLength || view.getUint32(localOffset, true) !== 0x04034b50) {
      throw new Error('bad_archive');
    }
    const lNameLen = view.getUint16(localOffset + 26, true);
    const lExtraLen = view.getUint16(localOffset + 28, true);
    const dataStart = localOffset + 30 + lNameLen + lExtraLen;
    const dataEnd = dataStart + compSize;
    if (dataEnd > zipBytes.byteLength) throw new Error('bad_archive');

    const slice = zipBytes.subarray(dataStart, dataEnd);
    let data;
    if (method === 0) {
      if (compSize > budget) throw new Error('archive_too_large');
      data = new Uint8Array(slice);
    } else if (method === 8) {
      data = await inflateRawBounded(slice, budget);
    } else {
      throw new Error('bad_archive');
    }
    if (crc32(data) !== expectedCrc) throw new Error('bad_archive');
    totalUncomp += data.byteLength;
    files.set(name, data);
  }
  return files;
}

function buildStoredZip(filesMap) {
  const te = new TextEncoder();
  const names = Array.from(filesMap.keys()).sort();
  const localParts = [];
  const cdParts = [];
  let offset = 0;

  for (const name of names) {
    const nameBytes = te.encode(name);
    const data = filesMap.get(name);
    const crc = crc32(data);

    const lh = new Uint8Array(30 + nameBytes.length);
    const lv = new DataView(lh.buffer);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(4, 20, true);
    lv.setUint16(8, 0, true); // stored
    lv.setUint32(14, crc, true);
    lv.setUint32(18, data.byteLength, true);
    lv.setUint32(22, data.byteLength, true);
    lv.setUint16(26, nameBytes.length, true);
    lh.set(nameBytes, 30);
    localParts.push(lh, data);

    const cd = new Uint8Array(46 + nameBytes.length);
    const cv = new DataView(cd.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true);
    cv.setUint16(6, 20, true);
    cv.setUint16(10, 0, true);
    cv.setUint32(16, crc, true);
    cv.setUint32(20, data.byteLength, true);
    cv.setUint32(24, data.byteLength, true);
    cv.setUint16(28, nameBytes.length, true);
    cv.setUint32(42, offset, true);
    cd.set(nameBytes, 46);
    cdParts.push(cd);

    offset += lh.byteLength + data.byteLength;
  }

  const cdOffset = offset;
  const cdSize = cdParts.reduce((s, p) => s + p.byteLength, 0);
  const eocd = new Uint8Array(22);
  const ev = new DataView(eocd.buffer);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, names.length, true);
  ev.setUint16(10, names.length, true);
  ev.setUint32(12, cdSize, true);
  ev.setUint32(16, cdOffset, true);

  const totalLen = offset + cdSize + 22;
  const out = new Uint8Array(totalLen);
  let pos = 0;
  for (const part of [...localParts, ...cdParts, eocd]) {
    out.set(part, pos);
    pos += part.byteLength;
  }
  return out;
}

async function computeCanonicalMembers(filesMap) {
  const te = new TextEncoder();
  const names = Array.from(filesMap.keys()).filter((k) => k !== 'SIGNATURE').sort();
  let table = '';
  for (const name of names) {
    const data = filesMap.get(name);
    const hash = bytesToHex(new Uint8Array(await crypto.subtle.digest('SHA-256', data)));
    table += `${name}\t${data.byteLength}\t${hash}\n`;
  }
  const packageDigest = bytesToHex(new Uint8Array(await crypto.subtle.digest('SHA-256', te.encode(table))));
  return { memberTable: table, packageDigest };
}

// Ed25519 public keys of small order (the sign bit masked off) and y at or above the field prime are
// refused before any signature is checked, as the app does (lib/features/plugins/ed25519_strict.dart):
// under such a key a made-up signature can verify.
const SMALL_ORDER_ED25519 = [
  '0000000000000000000000000000000000000000000000000000000000000000',
  '0100000000000000000000000000000000000000000000000000000000000000',
  '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05',
  'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a',
  'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
];

export function isWeakEd25519PublicKey(bytes) {
  if (!(bytes instanceof Uint8Array) || bytes.length !== 32) return true;
  const y = Uint8Array.from(bytes);
  y[31] &= 0x7f;
  const hex = bytesToHex(y);
  if (SMALL_ORDER_ED25519.includes(hex)) return true;
  if (y[31] === 0x7f && y[0] >= 0xed && y.slice(1, 31).every((b) => b === 0xff)) return true;
  return false;
}

async function verifyPublisherSignature({ pubKeyBase64, sigBase64, pluginId, publisherId, publisherKeyId, version, memberTable }) {
  const rawKey = b64ToBytes(pubKeyBase64);
  if (isWeakEd25519PublicKey(rawKey)) return false;
  const sig = b64ToBytes(sigBase64);
  if (sig.length !== 64) return false;
  const pubKey = await crypto.subtle.importKey('raw', rawKey, { name: 'Ed25519' }, false, ['verify']);
  const payload = new TextEncoder().encode(
    `${PLUGIN_SIGNATURE_DOMAIN}\npublisher\n${pluginId}\n${publisherId}\n${publisherKeyId}\n${version}\n${memberTable}`,
  );
  return crypto.subtle.verify('Ed25519', pubKey, sig, payload);
}

async function signMarketplaceReview({ pkcs8Base64, pluginId, publisherId, publisherKeyId, version, reviewTier, packageDigest }) {
  const key = await crypto.subtle.importKey('pkcs8', b64ToBytes(pkcs8Base64), { name: 'Ed25519' }, false, ['sign']);
  const canonical = `${PLUGIN_SIGNATURE_DOMAIN}\nmarketplace_review\n${pluginId}\n${publisherId}\n${publisherKeyId}\n${version}\n${reviewTier}\n${packageDigest}\n`;
  const sigBuf = await crypto.subtle.sign('Ed25519', key, new TextEncoder().encode(canonical));
  return bytesToB64(new Uint8Array(sigBuf));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;

    // A person who opens the address in a browser: to the page about plugins.
    if ((request.method === 'GET' || request.method === 'HEAD') && path === '/') {
      return Response.redirect('https://docs.zestssh.com/features/automation/plugins/', 302);
    }

    if (request.method === 'GET' && path === '/v1/catalog.json') {
      const obj = await env.PLUGINS_BUCKET.get('catalog.json');
      if (!obj) return new Response(JSON.stringify({ listings: [] }), { headers: { 'content-type': 'application/json' } });
      return new Response(obj.body, {
        headers: { 'content-type': 'application/json', 'cache-control': 'public, max-age=300' },
      });
    }

    if (request.method === 'GET' && path === '/v1/blocklist.json') {
      const obj = await env.PLUGINS_BUCKET.get('blocklist.json');
      if (!obj) return new Response('Blocklist not initialized', { status: 503 });
      return new Response(obj.body, {
        headers: { 'content-type': 'application/json', 'cache-control': 'public, max-age=60' },
      });
    }

    const dlMatch = /^\/v1\/packages\/([a-z0-9.-]+)\/(\d+\.\d+\.\d+)\.zestplugin$/.exec(path);
    if (request.method === 'GET' && dlMatch) {
      const [, pluginId, version] = dlMatch;
      const key = `packages/${pluginId}/${version}.zestplugin`;
      const obj = await env.PLUGINS_BUCKET.get(key);
      if (!obj) return new Response('Package not found', { status: 404 });
      if (env.DOWNLOAD_COUNTERS) {
        const cur = Number((await env.DOWNLOAD_COUNTERS.get(pluginId)) || '0');
        await env.DOWNLOAD_COUNTERS.put(pluginId, String(cur + 1));
      }
      return new Response(obj.body, {
        headers: { 'content-type': 'application/octet-stream', 'cache-control': 'public, max-age=86400, immutable' },
      });
    }

    if (request.method === 'POST' && path === '/v1/publish') {
      const authHeader = request.headers.get('authorization') || '';
      if (!authHeader.startsWith('Bearer ')) {
        return new Response(JSON.stringify({ error: 'Paid ZestSSH account token required to publish plugins.' }), {
          status: 401,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (!env.AUTH_VERIFY_URL || !env.MARKETPLACE_SIGNING_KEY_PKCS8 || !env.MARKETPLACE_CERT_JSON) {
        return new Response(JSON.stringify({ error: 'Publish service is awaiting owner signing key, cert, and auth provisioning.' }), {
          status: 503,
          headers: { 'content-type': 'application/json' },
        });
      }
      const authResp = await fetch(env.AUTH_VERIFY_URL, {
        method: 'POST',
        headers: { authorization: authHeader, 'content-type': 'application/json' },
        body: JSON.stringify({ requiredTier: 'squeezed' }),
      });
      if (!authResp.ok) {
        return new Response(JSON.stringify({ error: 'Paid Squeezed+ subscription verification failed.' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        });
      }
      const account = await authResp.json();
      const publisherId = String(account.publisherId || '');
      if (!publisherId) {
        return new Response(JSON.stringify({ error: 'Account has no bound publisher identity.' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        });
      }

      const bodyBytes = new Uint8Array(await request.arrayBuffer());
      let files;
      try {
        files = await parseSafeZip(bodyBytes);
      } catch (err) {
        return new Response(JSON.stringify({ error: `Archive validation failed: ${err.message}` }), {
          status: 400,
          headers: { 'content-type': 'application/json' },
        });
      }

      if (!files.has('manifest.json') || !files.has('SIGNATURE')) {
        return new Response(JSON.stringify({ error: 'Upload must include manifest.json and publisher SIGNATURE.' }), {
          status: 400,
          headers: { 'content-type': 'application/json' },
        });
      }

      const manifest = JSON.parse(new TextDecoder().decode(files.get('manifest.json')));
      const pluginId = String(manifest.id || '').trim();
      const version = String(manifest.version || '').trim();
      if (!/^[a-z0-9]+(\.[a-z0-9-]+){2,}$/.test(pluginId) || !/^\d+\.\d+\.\d+$/.test(version)) {
        return new Response(JSON.stringify({ error: 'Invalid manifest plugin id or semver version.' }), {
          status: 400,
          headers: { 'content-type': 'application/json' },
        });
      }
      if (pluginId.startsWith('com.affluentlabs.')) {
        return new Response(JSON.stringify({ error: 'The com.affluentlabs.* namespace is reserved for Official plugins.' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        });
      }

      const pubSigObj = JSON.parse(new TextDecoder().decode(files.get('SIGNATURE')));
      if (pubSigObj.publisherId !== publisherId) {
        return new Response(JSON.stringify({ error: 'SIGNATURE publisherId does not match authenticated account.' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        });
      }

      // Compute canonical digest DIRECTLY from validated upload members and verify publisher Ed25519 signature!
      const publisherKeyId = String(pubSigObj.publisherKeyId || '').trim();
      if (!/^[A-Za-z0-9._-]{1,128}$/.test(publisherKeyId) || /[\x00-\x1f\x7f]/.test(publisherId)) {
        return new Response(JSON.stringify({ error: 'Invalid publisher or key id.' }), {
          status: 400,
          headers: { 'content-type': 'application/json' },
        });
      }
      const { memberTable, packageDigest } = await computeCanonicalMembers(files);
      const pubValid = await verifyPublisherSignature({
        pubKeyBase64: pubSigObj.publisherPublicKey,
        sigBase64: pubSigObj.publisherSignature,
        pluginId,
        publisherId,
        publisherKeyId,
        version,
        memberTable,
      });
      if (!pubValid) {
        return new Response(JSON.stringify({ error: 'Publisher Ed25519 signature verification failed.' }), {
          status: 403,
          headers: { 'content-type': 'application/json' },
        });
      }

      // Enforce immutable publisher ownership per pluginId across versions.
      const ownerKey = `owners/${pluginId}.json`;
      const existingOwnerObj = await env.PLUGINS_BUCKET.get(ownerKey);
      if (existingOwnerObj) {
        const ownerRec = await existingOwnerObj.json();
        if (ownerRec.publisherId !== publisherId) {
          return new Response(JSON.stringify({ error: 'Plugin ID is owned by a different publisher.' }), {
            status: 403,
            headers: { 'content-type': 'application/json' },
          });
        }
      } else {
        const createdOwner = await env.PLUGINS_BUCKET.put(
          ownerKey,
          JSON.stringify({ pluginId, publisherId, createdAt: new Date().toISOString() }),
          { onlyIf: { etagDoesNotMatch: '*' } },
        );
        if (!createdOwner) {
          return new Response(JSON.stringify({ error: 'Plugin ID ownership race detected; retry publish.' }), {
            status: 409,
            headers: { 'content-type': 'application/json' },
          });
        }
      }

      // Sign canonical marketplace_review attestation and embed it directly into SIGNATURE inside ONE ZIP!
      const reviewTier = 'unverified';
      const marketplaceSignature = await signMarketplaceReview({
        pkcs8Base64: env.MARKETPLACE_SIGNING_KEY_PKCS8,
        pluginId,
        publisherId,
        publisherKeyId,
        version,
        reviewTier,
        packageDigest,
      });
      const completeSignature = {
        publisherId,
        publisherKeyId,
        publisherPublicKey: pubSigObj.publisherPublicKey,
        publisherRole: 'publisher',
        publisherSignature: pubSigObj.publisherSignature,
        marketplaceRole: 'marketplace_review',
        marketplaceCert: JSON.parse(env.MARKETPLACE_CERT_JSON),
        marketplaceSignature,
        reviewTier,
      };
      const finalFiles = new Map(files);
      finalFiles.set('SIGNATURE', new TextEncoder().encode(JSON.stringify(completeSignature)));
      const finalZipBytes = buildStoredZip(finalFiles);

      // ONE atomic immutable conditional R2 write containing both package members AND marketplace attestation!
      const pkgKey = `packages/${pluginId}/${version}.zestplugin`;
      const putResult = await env.PLUGINS_BUCKET.put(pkgKey, finalZipBytes, {
        onlyIf: { etagDoesNotMatch: '*' },
        customMetadata: { publisherId, pluginId, version, reviewTier, packageDigest },
      });
      if (!putResult) {
        return new Response(JSON.stringify({ error: 'Package version already exists and is immutable.' }), {
          status: 409,
          headers: { 'content-type': 'application/json' },
        });
      }

      return new Response(
        JSON.stringify({ ok: true, pluginId, version, publisherId, reviewTier, packageDigest }),
        { status: 201, headers: { 'content-type': 'application/json' } },
      );
    }

    return new Response('Not found', { status: 404 });
  },
};
