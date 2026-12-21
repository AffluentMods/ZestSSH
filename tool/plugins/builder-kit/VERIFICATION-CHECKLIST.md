# ZestSSH Community Plugin Verification Checklist (API v2)

Every community plugin submitted for the **Verified** badge in the ZestSSH Marketplace is audited against this checklist before an operational `marketplace_review` Ed25519 attestation is signed for its exact `(pluginId, version, publisherId, reviewTier, packageDigest)`.

## 1. Highest-Risk Combinations (Check First)
Reviewers MUST inspect any flagged **exfiltration pair** first:
- `hosts.read` + `network`
- `terminal.read` + `network`
- `commands.run` + `network`
- `keys.manage` + `network`
- `hosts.read` + `commands.run` (remote command execution can exfiltrate host metadata via outbound server traffic)
- `terminal.read` + `commands.run`
- `keys.manage` + `commands.run`

Also check every **highest-risk** standalone permission:
- `commands.run` (must require per-action user confirmation and stay scoped to user-approved hosts)
- `sftp.write` (must require per-action confirmation and never silently overwrite arbitrary files)
- `keys.manage` (must never touch `known_hosts` or host key pins)
- `hosts.write` (must never alter trust-on-first-use or host key verification settings)
- `network` (must list exact HTTPS domains in `manifest.domains`; zero wildcards, zero private/loopback/link-local targets)

## 2. Static & Package Integrity (`PluginChecker` 0 errors)
- [ ] `manifest.json` passes `PluginManifest.parse` with `apiVersion: 2`.
- [ ] `id` does NOT use the reserved `com.affluentlabs.*` namespace (reserved for Official Affluent Labs plugins).
- [ ] Publisher `SIGNATURE` is valid over canonical `zestssh-plugin-v1` archive members (no path traversal, symlinks, duplicate entries, case-insensitive collisions, or zip bombs).
- [ ] Zero dynamic code execution (`eval`, `new Function`).
- [ ] Zero remote image URLs in panel blocks (all images/icons must be local bundle assets or built-in Lucide icon names).
- [ ] Zero attempts to reference or modify `known_hosts` / host key pins.
- [ ] Zero hardcoded private keys or secrets in source files.
- [ ] Every `zest.*` privileged API call in source is declared in `manifest.permissions` with a plain-English `permissionReasons` justification.

## 3. Runtime & Privacy Verification
- [ ] Plugin renders cleanly inside the anti-spoofing `Plugin: <name>` frame using only the 19 standard building blocks.
- [ ] All risky permissions start OFF after install and require explicit user opt-in.
- [ ] Private KV storage stays within 5 MB / 1,000 keys and stores no plaintext SSH private keys or passwords.
- [ ] Works gracefully offline when Marketplace is unreachable.
- [ ] Does not emit per-user telemetry or phone-home beacons.

## 4. Sign-Off
When all checks pass, sign the `marketplace_review` attestation bound strictly to the reviewed `packageDigest` SHA-256. Any future version from the same `publisherId` starts as **Unverified** until its new digest completes review.
