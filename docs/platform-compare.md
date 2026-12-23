# How do the versions compare?

<!-- Draft for docs.zestssh.com (5.0, step 5.2), written from the code of ZestSSH 4.3.0, to be moved
there. It says what each version does today and why where a platform sets the limit; it promises
nothing. Demo data only. -->

ZestSSH runs on Windows, macOS and Linux computers, on Android phones and tablets, and on iPhone and iPad.
Your hosts, keys, snippets and settings are the same everywhere you sign in, and so is almost everything
you do with them: SSH, SFTP, FTPS, Telnet, Mosh, remote screens (VNC and RDP), jump hosts, port
forwarding, the Server Monitor, workflows, teams and Ask Astryx. What differs is what each kind of
device allows an app to do. This page lists those differences: computer and phone first, then Android
and iPhone.

## A computer and a phone

### What a computer has that a phone does not

- **Your system's SSH agent, smart cards and password managers.** On a computer, ZestSSH can use the
  keys in your system's SSH agent (including a PIV smart card or a hardware token), add a key from its
  vault to that agent, and read keys from 1Password, Bitwarden and KeePassXC. A phone has no system SSH
  agent, and those apps' command-line tools do not run there.
- **AI apps (MCP).** Claude Code, Cursor, VS Code and other AI apps on your computer can use ZestSSH
  through Settings > AI > MCP server, each step asked of you. This is a small server on your computer for apps
  on the same computer; a phone has no such apps to serve.
- **Workflows on a schedule while you work elsewhere.** A computer runs scheduled tasks while ZestSSH is
  open or in the tray (see "Scheduled tasks" below for phones).
- **The command line.** `zestssh admin` for team owners, and opening ZestSSH with a `zestssh://` link from
  a terminal.
- **More of the screen at once.** Split panes in any layout, the SFTP dock beside a session, saved
  workspaces of tabs, Run on hosts, broadcast to the hosts you pick, the command palette, a remote screen
  or the editor in a window of its own, the tray, and a menu bar on macOS.
- **Updates from ZestSSH itself.** A computer's copy from the website can update itself. Phones (and the
  Microsoft Store copy on Windows) update through their store.
- **Eternal Terminal**, which needs the `et` program (on Windows through WSL).
- **Dropping files** on a terminal (they are uploaded and their path is typed), on the Keys page and on
  the Import window.
- **Buying team seats**, from Settings on the computer. App Store and Google Play rules do not let an app
  send you to pay somewhere else, so a phone says where to buy them instead.

### What a phone has that a computer does not

- **The keys row** above the keyboard, with Esc, Tab, Ctrl, arrows and your own keys.
- **A photo, not just a file,** when you send something to a server: "Photo" or "File".
- **A security key over NFC or USB** to make an SSH key on a FIDO2 key (sk-ed25519) and sign in with it
  (on iPhone over NFC). On a computer, make such a key with `ssh-keygen -t ed25519-sk` and use it through
  your system's agent.
- **Home screen widget and app icon shortcuts** to your recent hosts.
- **Scanning a QR code** to add a host someone shared or to join a team.
- **Buying Squeezed in the app** through the App Store or Google Play. On a computer you buy it on
  zestssh.com and sign in.

### Sessions in the background

On a computer, sessions, port forwards and remote screens keep running whatever window is in front.

On **Android**, they keep running while ZestSSH shows its notification (a foreground service).

On **iPhone and iPad**, iOS suspends an app soon after you leave it, and no background mode fits an SSH
client, so open sessions and port forwards stop. ZestSSH tells you when you come back and reconnects
where you turned that on. A remote screen gets about 30 seconds to close cleanly.

### Scheduled tasks

A computer runs them while ZestSSH is open or in the tray. On Android, a task fires even when ZestSSH
is closed; it runs by itself while ZestSSH is on screen, and otherwise shows a notification to tap to
run it (Android does not let an app open itself from the background). iOS does not let an app run tasks
on a schedule in the background, so the iPhone and iPad show what a schedule would do but do not run it.

### Free plan

The free plan has 5 sessions open at once on a computer and 3 on a phone or tablet.

## A tablet

On a tablet with a large screen (an iPad, or an Android tablet held on its side), ZestSSH can use the
computer's layout at touch size: tabs, split panes, the SFTP dock, the command palette and the
computer's Settings. "Layout on a large screen" in Settings chooses between that and the phone's tabs
however the tablet is held. What needs a computer
(the system SSH agent, AI apps, the tray, windows of their own) stays the computer's.

## Android and iPhone

### What Android has

- **A local terminal** on the phone itself (`/system/bin/sh`). iOS does not let an app start other
  programs, so the iPhone has none.
- **Sessions and port forwards in the background**, as above.
- **Automation from other apps with the output back:** Tasker, MacroDroid and others can connect, run a
  command, a snippet, a batch or a workflow, and get what it printed and its exit status.
- **Launcher shortcuts** for New connection, Import SSH config and Snippets, besides your recent hosts.
- **Volume keys as Page Up and Page Down** in a terminal (iOS gives apps no access to them).
- **A security key over USB** as well as NFC.

### What the iPhone and iPad have

- **Siri and the Shortcuts app:** Run SSH Command, Run SSH Snippet and Connect. Each opens ZestSSH and
  asks you before anything runs, so the Shortcut gets "Command sent" rather than the output.
- **Your data in the iPhone's own backup** (the database is encrypted; its key stays on this iPhone).
  On Android, ZestSSH leaves itself out of the system backup: use its own encrypted backup in Settings
  instead.

### Where they are the same

Everything else: hosts, keys, sync, SFTP, remote screens, workflows run by hand, teams, the home screen
widget and app icon shortcuts, and buying in the app through each store.

## Notes for each computer

- **Windows** has the most of remote screens: H.264 for RDP, one screen across all your monitors, and
  system keys (the Windows key, Alt+Tab) sent to the remote computer in full screen. It also imports
  PuTTY's saved sessions straight from the registry (elsewhere, export them to a .reg file first) and
  unlocks with Windows Hello.
- **macOS** unlocks with Touch ID, keeps the vault's key in the Secure Enclave on Macs that have one,
  and can use the system's `mosh` and `et` programs.
- **Linux** has no system speech recognition, so no voice typing, and unlocks with your PIN (there is no
  fingerprint plugin for Linux apps). Copying a redacted screenshot saves it to a file. Installed from
  the ZestSSH apt or dnf repository, it updates with your package manager.
