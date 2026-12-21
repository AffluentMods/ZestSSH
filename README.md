<p align="center">
  <a href="https://zestssh.com"><img src="docs/media/banner.jpg" width="640" alt="ZestSSH, the fresh SSH client, by Affluent Labs"></a>
</p>

<h1 align="center">ZestSSH</h1>

<p align="center"><b>An open-source SSH, SFTP, RDP and VNC client</b> for Windows, macOS, Linux, Android and iOS</p>

<p align="center">
  <a href="https://github.com/AffluentMods/ZestSSH/actions/workflows/ci.yml"><img src="https://github.com/AffluentMods/ZestSSH/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-blue.svg" alt="License: GPL-3.0-only"></a>
  <img src="https://img.shields.io/badge/platforms-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-555.svg" alt="Platforms: Windows, macOS, Linux, Android, iOS">
  <a href="https://docs.zestssh.com"><img src="https://img.shields.io/badge/docs-docs.zestssh.com-0A7.svg" alt="Docs"></a>
  <a href="https://discord.gg/NnkUwxSdFX"><img src="https://img.shields.io/badge/Discord-join-5865F2.svg?logo=discord&logoColor=white" alt="Discord"></a>
</p>

<p align="center">
  <a href="#install"><b>Install</b></a> ·
  <a href="https://docs.zestssh.com"><b>Docs</b></a> ·
  <a href="https://zestssh.com/security"><b>Security</b></a> ·
  <a href="BUILDING.md"><b>Build it yourself</b></a>
</p>

ZestSSH puts your servers and computers in one app, the same on every device you own: SSH terminals, files,
keys, tunnels and remote desktops, with sync that is end-to-end encrypted. This repository is its full source,
the same code the official builds are made from, under the GPL.

An app that holds your keys and talks to your servers should be one you can read. How it signs in, what it
negotiates, where your data goes and what it never sends are all here, and the
[security whitepaper](https://zestssh.com/whitepaper/whitepaper.pdf) ties each claim it makes to the code that
does it.

## What is new in 5.4

- **Several sign-ins on a host.** The host form has one card per sign-in, each with a user and a key or a saved
  password. The same key can be on a host more than once, so one key signs in to `db-primary` as `deploy` and as
  `postgres` without being imported twice.
- **Hosts on chosen networks only.** A host can be set to Only chosen networks: on every other network, and where
  ZestSSH cannot read which network the device is on, nothing is dialled, not a session, a test, a monitor, a script
  or a jump through that host. A network can also need all of its rules at once.
- **Several networks at once.** Every network whose rules match is in use, in the order of your list, and each host
  goes by the first one that has a rule for it: at home with Tailscale up, the homelab goes direct and the remote
  servers go over Tailscale. Two switches cover a VPN that takes all your traffic and an overlay that keeps working
  through it.
- **What the AI may do, in words.** ZestSSH AI is set to Ask before everything, Read on its own and ask before
  changes, or Only read, never change. A command it proposes can be run, pasted into the terminal without Enter for
  you to read and run yourself, or turned down.
- **Keys that stay on the device** (since 5.3). An SSH key made inside the Secure Enclave of an iPhone, iPad or Mac,
  or an Android phone's secure hardware, cannot be copied or exported, and the device asks for you each time it
  signs in.
- **Free for more** (since 5.2). Sessions are unlimited on every plan, and ZestSSH AI is free with one AI set up:
  Anthropic, OpenAI, a local model or another compatible service, with your own key.
- **And since 5.0:** a new tab page on a computer that searches hosts, tabs and workspaces, Ansible inventories in and
  out, keys in PKCS#8 form, crash reports that stay on your device unless you send them, and a window that opens
  where you left it.

## A look

The hosts, addresses and desktops in these pictures are made-up demo data.

<p align="center">
  <img src="docs/images/hero.webp" width="820" alt="ZestSSH on a computer: hosts, a terminal and a remote desktop in tabs">
</p>

<table>
  <tr>
    <td align="center" width="50%"><img src="docs/images/ai.webp" alt="ZestSSH AI asking before it runs a command: Run on web-01, Paste, don't run, or Not now"><br><b>AI that asks first</b></td>
    <td align="center" width="50%"><img src="docs/images/scripts.webp" alt="A script and what it will do, before it runs"><br><b>Scripts</b></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/remote-screen.webp" alt="A remote screen opened through ZestSSH Host in a ZestSSH tab"><br><b>Remote desktops</b></td>
    <td align="center"><img src="docs/images/files.webp" alt="The two-pane SFTP browser"><br><b>Files</b></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/images/sign-ins.webp" alt="A host's sign-ins in the host form: one key, signing in as two users"><br><b>Sign-ins on a host</b></td>
    <td align="center"><img src="docs/images/networks.webp" alt="A host's Networks, set to Only chosen networks: allowed on one, denied on another, through a jump host on a third"><br><b>Chosen networks</b></td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/phone.webp" width="220" alt="ZestSSH on a phone"><br>
  <sub>And on phones and tablets.</sub>
</p>

## What it does

| | |
|---|---|
| **SSH and terminal** | Ed25519, Ed448, ECDSA and RSA keys (OpenSSH, PuTTY and PKCS#8 files), keys made in the device's secure hardware, OpenSSH certificates, FIDO2 security keys, the system's agent, agent forwarding, several sign-ins on a host, jump hosts, port forwarding, Mosh (built in) and Eternal Terminal, tmux sessions, split panes. |
| **Networks** | Rules for a host on each network (another address, port, user, key, jump hosts or proxy), and hosts that are reachable only on the networks you chose. |
| **Files** | SFTP with two panes, FTPS, a text editor, folder sync. |
| **Remote screens** | VNC and RDP (through an SSH host, directly over TLS, or through an RD Gateway), X programs and the Proxmox console, in the app's own engine (a fork of vnc-rs, and IronRDP). RDP with up to four displays and sound; the clipboard both ways. ZestSSH Host, a free install, makes a Windows or Linux computer's screen reachable through SSH only. |
| **Automation** | Snippets, workflows, scripts in JavaScript, TypeScript and Python (SecureCRT's `crt` scripts too), links and Shortcuts. A script shows what it will do before it runs. |
| **Plugins** | Signed plugins in a sandbox. Each one reaches only the hosts you choose, and every plugin is free. |
| **AI** | ZestSSH AI with your own model (Anthropic, OpenAI, a local model or a compatible service), and on a computer an MCP server for your own AI apps. Both reach only the hosts you allowed and ask before they act. |
| **Local data** | An SQLCipher database (Drift), its key in the system's keystore. |
| **Sync** | End-to-end encrypted (Argon2id and AES-256-GCM), free through your own storage (WebDAV, S3-compatible storage, Google Drive), or hosted by ZestSSH Cloud. |
| **Teams** | Shared vaults, roles, team certificates and session sharing, with a ZestSSH Cloud account. |
| **Accessibility** | Screen readers, the keyboard alone and larger text, in 12 languages. |

## Install

| Platform | Where |
|---|---|
| Windows 10 and 11 | [Microsoft Store](https://apps.microsoft.com/detail/9N0VS6Q0PQ1M), `winget install AffluentLabs.ZestSSH`, or the installer at [zestssh.com/download](https://zestssh.com/download) |
| macOS 13 Ventura or later | [zestssh.com/download](https://zestssh.com/download) |
| Linux, x86_64 | [zestssh.com/download](https://zestssh.com/download): a tarball, and apt and dnf repositories |
| Android 8.0 or later | [Google Play](https://play.google.com/store/apps/details?id=com.affluentlabs.zestssh) |
| iOS and iPadOS 15 or later | [App Store](https://apps.apple.com/app/zestssh/id6760552523) |

Or build it from this source (below).

## Building

```
flutter pub get
flutter gen-l10n
flutter run
```

Flutter 3.50.0 (`.fvmrc`) and rustup are needed on every platform. [BUILDING.md](BUILDING.md) has the steps for
each platform, the build settings ([`.env.example`](.env.example)), the tests and the known gotchas. The tests:

```
flutter test --dart-define=ZEST_ORCHARDS=true
```

| Platform | Build host | Needs |
|---|---|---|
| Windows 10 and 11, x64 | Windows | Visual Studio C++ tools and OpenSSL 3 |
| Linux, x86_64 | Linux | GTK 3, libsecret, OpenSSL 3, ALSA |
| macOS 13 Ventura or later | macOS | Xcode, CocoaPods |
| Android 8.0 or later | any | Android SDK and NDK, JDK 17 |
| iOS 15 or later | macOS | Xcode, CocoaPods, an Apple developer team |

A build of your own is a community build: everything that runs on your device works, and what needs ZestSSH's
servers (signing in, ZestSSH Cloud, teams, purchases, the updater) is left out. Official release builds are
compiled with `--obfuscate --split-debug-info`, and their debug symbols are kept off this repository so that
crash reports can be read back; a build of your own needs neither.

## How development works

ZestSSH is made by Affluent Labs LLC. Day-to-day development happens in a private repository, and the source of
each release lands here as one commit, through an export that leaves out internal notes and checks the tree for
secrets. All the code the official builds are compiled from is here; their signing keys, store settings and
service configuration files are not. [CI](.github/workflows/ci.yml) runs the analyzer and the tests on every push
and pull request.

ZestSSH is free to download and use, with no account. Two paid parts help pay for it, each a one-time purchase,
not a subscription:

- **Squeezed** unlocks more of the app: custom themes, scripting, plugins, more than one AI app through the MCP server,
  saved AI profiles and more.
- **Juiced** is ZestSSH Cloud hosting your encrypted sync, so you do not need storage of your own.

Sync itself is free: point it at your own WebDAV, S3-compatible storage or Google Drive. The checks that decide
what a purchase unlocks live in the app's code, here, where you can read them. Prices are at
[zestssh.com/pricing](https://zestssh.com/pricing).

## Repository layout

```
lib/                  the app (Riverpod, GoRouter; screens in lib/ui and lib/features)
packages/
  zest_ssh_core/      the SSH library, a fork of dartssh2 (MIT)
  zest_native/        the Rust library: FTPS, the remote screen engine, Mosh and the script engine
  xterm/              the terminal renderer, a fork of xterm.dart (MIT)
  flutter_pty/        local terminals, a fork (MIT)
  desktop_multi_window/  detached windows, a fork (Apache-2.0)
  speech_to_text_windows/  speech to text on Windows, a fork (BSD-3-Clause)
  lucide_icons/       the Lucide icons for Flutter, a fork (ISC)
host/                 the ZestSSH Host for Windows and Linux
test/                 the tests (flutter test)
tool/                 developer tools: test servers, licence notices and checks
third_party/          the licences the app shows: its own, and those of its fonts and copied code
docs/                 design notes, the scripting reference, the error codes and the self-hosted sync guide
```

[architecture.md](architecture.md) maps the code in more detail. The SSH library is also published on its own, with
its security posture spelled out, at [AffluentMods/zest_ssh_core](https://github.com/AffluentMods/zest_ssh_core).

## Contributing

Issues and pull requests are welcome. A pull request is reviewed here; when it is taken, it is applied to the
development tree with you as its author and appears here with the next release. Contributions are accepted under
the contributor licence agreement in [CLA.md](CLA.md) (you keep your copyright), and
[CONTRIBUTING.md](CONTRIBUTING.md) says how a change is made and reviewed. Questions and ideas are also welcome on
[Discord](https://discord.gg/NnkUwxSdFX).

## Security

The [security whitepaper](https://zestssh.com/whitepaper/whitepaper.pdf) describes how ZestSSH protects your keys,
your data and your sync, and [zestssh.com/security](https://zestssh.com/security) sums it up.

Please do not report a security problem in a public issue. Email support@zestssh.com; the disclosure policy is at
https://zestssh.com/security-disclosure, and in [SECURITY.md](SECURITY.md).

## Licence

ZestSSH is free software, licensed under the GNU General Public License version 3 only ([LICENSE](LICENSE)), with an
additional permission under its section 7 ([LICENSE-EXCEPTION.txt](LICENSE-EXCEPTION.txt)) that lets the app be
linked with the closed libraries its official builds use: on Android, Google Play services, ML Kit, Firebase, the
Google Play libraries and the Amazon Appstore SDK, and the others that file lists. SPDX: `GPL-3.0-only`, with that
permission. Versions released before 4.0 were not published under this licence.

© 2026 Affluent Labs LLC. All rights reserved.

The packages under `packages/` that carry a LICENSE file of their own keep it (zest_ssh_core, xterm and flutter_pty
are MIT), as do the vendored code and crates in `packages/zest_native/rust` and the fonts and code in
`third_party/`. The app lists these licences under About, Open source licenses (native libraries on Windows and
Linux). [NOTICE](NOTICE) sums it up.

"ZestSSH" and its logo are trademarks of Affluent Labs LLC and are not licensed under the GPL: see
[TRADEMARKS.md](TRADEMARKS.md).
