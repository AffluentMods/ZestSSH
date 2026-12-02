# The ZestSSH Host for Linux

<!-- Draft for docs.zestssh.com (5.0, step 6.2). The labels in quotes are the app's English. Demo data
only. The packages are signed by the ZestSSH repository's key where they are published. -->

The ZestSSH Host makes a Linux computer's screen reachable from ZestSSH through SSH only: install the
package, or push it with your configuration tool, and ZestSSH opens the screen of the account it signs
in as, with no port typed and no screen port open to the network.

## What it sets up

- **sshd**, your distribution's own (`openssh-server`). It is the only thing that listens on the
  network.
- **Who may sign in:** your admins' public keys (in the account's `~/.ssh/authorized_keys`), or your
  team's SSH certificate authority, with the principals each account accepts. SSH takes keys and
  certificates only, unless `KEYS_ONLY=0` (set it where people already sign in over SSH with a password).
  Never before one of those ways in works: until `host.conf` names an admin key or a CA, the Host
  changes nothing in sshd.
- **The account's own VNC server**, started by the desktop as the person signs in: `x11vnc` on an X11
  desktop, `wayvnc` on a wlroots Wayland desktop (Sway and others). It runs as that account and listens
  on a Unix socket, `~/.zestssh-host/vnc.sock`, in a folder only that account (and root) can enter: no
  TCP port at all, and no VNC password to keep, since the folder is the lock. ZestSSH reaches it through
  SSH, signed in as that account.

- **Attended mode**, if you ask for it: no VNC server runs until someone is let in. When ZestSSH
  connects, the person at the screen is asked (the desktop's own dialog, zenity, with Deny as its default
  button) who asks and whether to allow it; no answer in 30 seconds is Deny. After a Deny nothing is
  asked for 30 seconds (after three in ten minutes, for an hour): what comes then is closed unasked.
  Allowed, the server starts for that one connection, a mark shows while the screen is seen (click it to
  stop), and the connection ends at the time limit. Every question, its answer and every end is in the
  journal. A desktop without zenity cannot show the mark, so there attended mode refuses every
  connection.
- **What attended mode is not:** a control against someone who can sign in as that account, or as root.
  They can start a screen server of their own; the question asks the person at the screen for an honest
  admin.

Not in version A: the login screen (nobody signed in at the computer), and GNOME's and KDE's own Wayland
sessions (they have their own remote desktop, which the Host does not set up yet).

## Installing

Debian and Ubuntu:

```
sudo apt install ./zestssh-host_0.1.0_all.deb
```

Fedora, RHEL and openSUSE:

```
sudo dnf install ./zestssh-host-0.1.0-1.noarch.rpm
```

The package brings sshd and a VNC server from your distribution, and adds
`/etc/xdg/autostart/zestssh-host-vnc.desktop`, which starts the account's VNC server at each sign-in.
Sign out and in again once after installing.

Installing changes nothing in sshd until `host.conf` names a way in. With `host.conf` as the package
brings it (no admin key, no CA), the install leaves sshd, password sign-in included, as it was, and says
(on the terminal and in the journal):

```
ZestSSH Host is installed but not configured: add admin keys or a CA to /etc/zestssh-host/host.conf, then run zestssh-host configure
```

`zestssh-host status` says the same until then. Fill in `host.conf` (below) and run
`sudo zestssh-host configure`; a configuration tool does both (see "Pushing it to many computers").

## Settings

`/etc/zestssh-host/host.conf`, then `sudo zestssh-host configure`:

| Setting | What it does | Default |
|---|---|---|
| `ADMIN_ACCOUNT` | The account whose `authorized_keys` takes the admin keys | |
| `ADMIN_KEY` | An admin's public key; one line per key | |
| `CA_KEY` | Your team CA's public key | |
| `PRINCIPALS` | `principal=account` pairs, spaces or commas between them (with `CA_KEY`) | |
| `MODE` | `unattended`, or `attended`: the person at the screen is asked first (taken at their next sign-in) | `unattended` |
| `ATTEND_LIMIT` | Attended: the most minutes one connection may last | `60` |
| `KEYS_ONLY` | `1` turns SSH password sign-in off (only with an admin key or CA that works, see below); `0` leaves it as the machine had it | `1` |

Example:

```
ADMIN_ACCOUNT=ops
ADMIN_KEY=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample admin@example.com
CA_KEY=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleCA ca@example.com
PRINCIPALS=ops=ops,helpdesk=ops
KEYS_ONLY=1
```

What `configure` writes:

- `/etc/ssh/sshd_config.d/05-zestssh-host.conf`: `TrustedUserCAKeys` and `AuthorizedPrincipalsFile`
  where there is a CA, and password sign-in off unless `KEYS_ONLY=0`. It is checked with `sshd -t` first:
  where sshd would not take it, nothing changes and `configure` says why. Your `sshd_config` must include
  `sshd_config.d` (Debian 11, Ubuntu 20.04, Fedora 33, RHEL 9 and later do).
- `/etc/zestssh-host/ca.pub` and `/etc/zestssh-host/principals/<account>`.
- The admin keys into the account's `authorized_keys`, each line marked `zestssh-host`: only the key's
  type and base64 are kept. The file is written as the account itself, never by root. They go in, and
  are read back, before sshd's settings change; where sshd refuses its settings, the Host's lines of
  before are put back.
- `/etc/zestssh-host/host.json`.

What `configure` refuses, changing nothing:

- **No way in:** no `ADMIN_KEY` and no `CA_KEY`. Not configured yet, it says the "installed but not
  configured" line above (exit code 3); configured before, it says "host.conf names no admin key and no
  CA: nothing changed" (`sudo zestssh-host unconfigure` takes the Host's settings away).
- **Keys only with nothing that works:** `KEYS_ONLY=1` where sshd would take none of the admin keys
  (its `AuthorizedKeysFile` for `ADMIN_ACCOUNT` is not `~/.ssh/authorized_keys`, or
  `PubkeyAuthentication` is off) and no certificate of the CA (`PubkeyAuthentication` off for every
  account in `PRINCIPALS`): "keys only (KEYS_ONLY=1) refused: it would turn SSH passwords off with no
  working admin key or CA", and why. Fix sshd, or set `KEYS_ONLY=0`. With `KEYS_ONLY=0` the same
  settings are applied, with a warning.

Every change is in the journal: `journalctl -t zestssh-host`.

## Pushing it to many computers

With Ansible, for example:

```yaml
- name: ZestSSH Host
  hosts: workstations
  become: true
  tasks:
    - name: Its settings
      ansible.builtin.copy:
        dest: /etc/zestssh-host/host.conf
        content: |
          ADMIN_ACCOUNT=ops
          CA_KEY={{ team_ca_public_key }}
          PRINCIPALS=ops=ops
          KEYS_ONLY=1
        mode: "0644"
    - name: The package
      ansible.builtin.apt:
        deb: /srv/packages/zestssh-host_0.1.0_all.deb
    - name: Settings taken
      ansible.builtin.command: zestssh-host configure
```

## Opening the screen

In ZestSSH, on the computer's SSH host: the host's menu, "Find its screen (ZestSSH Host)". ZestSSH signs
in, reads `host.json`, and keeps the screen as a screen of that host: from then on it is one tap in the
host's menu.

## Checking it

```
zestssh-host status
```

says whether the Host is configured (and if not, what to do), what is set up, and whether this
account's screen is running.

## Removing it

`sudo apt remove zestssh-host` (or `dnf remove`) takes the Host's sshd settings, the CA and principals
files, the admin keys it added and `host.json` away, and leaves sshd and the rest of `authorized_keys`
as they were. `apt purge` also removes `/etc/zestssh-host`.
