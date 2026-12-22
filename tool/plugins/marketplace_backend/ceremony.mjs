#!/usr/bin/env node
// ZestSSH 6.0 Offline Plugin Root Key & Official Package Signing Ceremony CLI.
//
// Run ONCE in the life of the marketplace: it makes NEW keys, and every released app trusts only the root key it
// was built with. To sign a new blocklist or plugin version with the keys that exist, use sign.mjs.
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
import {
  REPO_ROOT,
  catalogListing,
  collectPluginFiles,
  createOperationalCert,
  isInsideGitRepo,
  pkcs8DerB64,
  pkcs8Pem,
  rawEd25519PublicKeyB64,
  signBlocklist,
  signOfficialPackage,
} from './signing.mjs';

function parseArgs(argv) {
  let outDir = null;
  let newKeys = false;
  let pluginDir = path.join(REPO_ROOT, 'tool', 'plugins', 'official', 'ssh-access-auditor');
  let validDays = 365;
  let blocklistDays = 30;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--new-keys') {
      newKeys = true;
    } else if (a === '--out' && i + 1 < argv.length) {
      outDir = argv[++i];
    } else if (a === '--plugin-dir' && i + 1 < argv.length) {
      pluginDir = argv[++i];
    } else if (a === '--valid-days' && i + 1 < argv.length) {
      validDays = Number(argv[++i]);
    } else if (a === '--blocklist-days' && i + 1 < argv.length) {
      blocklistDays = Number(argv[++i]);
    } else if (a === '--help' || a === '-h') {
      console.log(
        'Usage: node tool/plugins/marketplace_backend/ceremony.mjs --new-keys --out <external-dir> [--plugin-dir <dir>] [--valid-days 365] [--blocklist-days 30]',
      );
      process.exit(0);
    }
  }
  return { newKeys, outDir, pluginDir, validDays, blocklistDays };
}

function main() {
  const { newKeys, outDir, pluginDir, validDays, blocklistDays } = parseArgs(process.argv.slice(2));
  if (!newKeys) {
    console.error('Refused: this makes NEW keys, and every released app would refuse what they sign. To sign with the keys that exist, use sign.mjs. For a first ceremony, add --new-keys.');
    process.exit(5);
  }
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

  // 3. Package and dual-sign the official plugin.
  const { manifest, packageDigest, zipBytes } = signOfficialPackage({
    files: collectPluginFiles(pluginDir),
    officialKeyId,
    officialPrivateKey: officialPub.privateKey,
    officialPublisherCert,
    marketplacePrivateKey: mkt.privateKey,
    marketplaceCert,
  });

  const pkgOutDir = path.join(r2Dir, 'packages', manifest.id);
  fs.mkdirSync(pkgOutDir, { recursive: true });
  const pkgPath = path.join(pkgOutDir, `${manifest.version}.zestplugin`);
  fs.writeFileSync(pkgPath, zipBytes);

  // 4. The first catalog.
  const catalog = { listings: [catalogListing(manifest, packageDigest, 'Security')] };
  fs.writeFileSync(path.join(r2Dir, 'catalog.json'), `${JSON.stringify(catalog, null, 2)}\n`);

  // 5. The first blocklist, with nothing on it.
  const blocklist = signBlocklist({
    seq: 1,
    issuedAt: blocklistIssuedAt,
    expiresAt: blocklistExpiresAt,
    revokedKeyIds: [],
    blockedPluginIds: [],
    blockedDigests: [],
    reasons: {},
    rootPrivateKey: root.privateKey,
  });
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
