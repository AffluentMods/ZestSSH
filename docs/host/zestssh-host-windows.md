# The ZestSSH Host for Windows

<!-- Draft for docs.zestssh.com (5.0, step 6.1). The labels in quotes are the app's English. Demo data
only. Unsigned builds until the code-signing certificate is in place. -->

The ZestSSH Host makes a Windows computer's screen reachable from ZestSSH through SSH only: install it,
or push it to many computers, and ZestSSH opens each one's screen in one tap, with no port typed and no
screen port open to the network.

## What it sets up

- **OpenSSH Server**, Windows' own, started with Windows. It is the only thing that listens on the
  network, and only on the networks you allow (Domain and Private by default).
- **Who may sign in:** your admins' public keys, or your team's SSH certificate authority, with the
  principals each account accepts. Where the Host adds OpenSSH Server or starts it, SSH takes keys and
  certificates only; where it already ran, passwords are left as they were. `KEYSONLY` chooses either
  way.
- **TightVNC Server** as a service, listening on 127.0.0.1 only, with a random password that only
  administrators can read. ZestSSH reads it through SSH after signing in; nobody types it.
- **Windows' own Remote Desktop**, if you ask for it, reachable through SSH only. Remote Desktop listens
  on every network, and Windows Firewall, with its Remote Desktop rules off, is what keeps it to SSH: the
  Host turns it on only where the firewall is on for every network, blocks what no rule lets in, and has
  no other rule that lets port 3389 in (where Remote Desktop is on already, its own rules must be off
  too). Otherwise the install stops, and nothing is changed. Not in attended mode: Remote Desktop
  signs in without asking the person at the screen and has no time limit, so the install refuses the
  two together (the Host's own screen server, below, is the way to Remote Desktop that asks). Installed
  again without it, Remote Desktop the Host turned on is turned off.
- **The Host's own screen server**, if you ask for it (`OWNSCREEN=1`): a Remote Desktop server made for
  ZestSSH, on 127.0.0.1 only, with a one-time secret for each connection that only administrators can
  read. It shows the screen of the person signed in at the computer, and in attended mode asks them with
  a box their own programs cannot answer. See [the Host's own screen server](zestssh-host-own-screen.md).
- **Attended mode**, if you ask for it: the person at the computer is asked before anyone sees the
  screen, and no answer in 30 seconds is No. TightVNC's tray icon shows while the screen is seen, and a
  VNC connection ends at the time limit (`ATTENDLIMIT`): the Host's task, run every minute as SYSTEM,
  ends one that has lasted longer, and says so in `host.log`. The time limit is the VNC screen's: with
  the Host's own screen server the person ends a viewer with Stop on the bar at the top of their screen. Attended mode asks the person at the screen for
  an honest admin; it is not a control against an administrator, who can change TightVNC's settings.
  It covers TightVNC only, so it is never installed with `RDP=1`; Remote Desktop that someone turned
  on outside the Host is theirs to turn off.

## Installing

Run the MSI as an administrator, or push it with Intune or Group Policy:

```
msiexec /i ZestSSH-Host.msi /qn ADMINKEYS="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample admin@example.com"
```

| Property | What it does | Default |
|---|---|---|
| `ADMINKEYS` | One or more admin public keys, `;` between them | |
| `ADMINKEYSFILE` | A file of public keys, a line each | |
| `CAKEY` | Your team CA's public key | |
| `PRINCIPALS` | `principal=account` pairs, `;` between them (with `CAKEY`) | |
| `MODE` | `unattended` or `attended` | `unattended` |
| `ATTENDLIMIT` | Minutes a VNC session may last in attended mode (the Host's own screen server has none: the person ends a viewer with the on-screen bar's Stop) | `60` |
| `KEYSONLY` | `1` turns SSH password sign-in off, `0` leaves it as it was; `auto`: off where the Host adds or starts OpenSSH Server | `auto` |
| `RDP` | `1` turns on Windows' Remote Desktop, through SSH only; not with `MODE=attended` | `0` |
| `OWNSCREEN` | `1` runs the Host's own screen server, the service "ZestSSH Host screen" | `0` |
| `OWNSCREENASK` | Attended mode, the Host's own screen server: seconds the person has to answer (5 to 120) | `60` |
| `SSHPROFILES` | The networks SSH is let in from: `Domain`, `Private`, `Public` or `Any` | `Domain,Private` |
| `CONFIG` | A JSON file with any of these settings (in a folder only administrators can change) | |

Give at least one admin key or a CA. Without the MSI, the same is done by
`ZestSSHHost.ps1 -Action Install -AdminKeys "..."` from an elevated PowerShell.

Only an administrator decides these settings. The MSI is installed by an administrator, or by a tool that
runs as SYSTEM (Intune, Group Policy); it refuses anyone else. A `CONFIG` or `ADMINKEYSFILE` that a
standard account owns or may change, or that is in a folder it may write to, is refused, and nothing is
changed. A repair (`msiexec /f`, which any account may start) reinstalls the files and changes nothing of
the configuration; Settings offers no Repair or Modify.

Upgrading: install the new MSI over the old one. Given none of `ADMINKEYS`, `ADMINKEYSFILE`, `CAKEY` or
`CONFIG`, the Host keeps the settings it was installed with last (all of them); given any, the settings
given are used. An install or upgrade that fails is rolled back: what it changed is undone, and a Host
that was there before it is left as it was.

## Opening the screen in ZestSSH

Add the computer to ZestSSH as an SSH host, signed in with one of the admin keys or a certificate from
your CA. In the host's menu, choose "Find its screen (ZestSSH Host)": ZestSSH reads the Host's settings
through SSH, saves the screen as "pc-01 screen" under the host, and opens it. From then on the screen
is in the host's menu, one tap away. Where the Host's own screen server is on, that is the screen
ZestSSH opens; the account ZestSSH signs in as must then be an administrator on the computer.

## Removing it

Uninstall "ZestSSH Host" from Settings, or `msiexec /x`. It removes TightVNC, the Host's own screen
server and its service, its own settings, the keys it added and its firewall rule. OpenSSH Server stays unless the Host installed it. The Host's log
(`%ProgramData%\ZestSSH Host\host.log`) is kept.

## Good to know

- TightVNC is free software under the GPL; the Host includes it unchanged, with its licence.
- The VNC password guards the screen from other people signed in to the same computer; from the
  network, only SSH answers.
- In attended mode with nobody signed in at the computer, there is nobody to ask, so the connection is
  refused.
- The Host keeps its files in `%ProgramData%\ZestSSH Host`, a folder only administrators and SYSTEM may
  change. Any account can make a folder in ProgramData, so a folder of that name that was there before
  and is not theirs alone is never used: the Host moves it aside (`ZestSSH Host.untrusted-<time>`, said
  in `host.log`) and makes its own. While another program holds a file in it open, it cannot be moved,
  and the install stops with a message; sign that account out, delete the folder, and install again.
  The same holds for OpenSSH's own folder, `%ProgramData%\ssh`: one that others may change stops the
  install, and nothing is changed.
