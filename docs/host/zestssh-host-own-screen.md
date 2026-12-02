# The ZestSSH Host's own screen server (Windows)

<!-- Draft for docs.zestssh.com (5.0, the ZestSSH Host's version B). The labels in quotes are the app's
English. Demo data only. Unsigned builds until the code-signing certificate is in place. -->

The ZestSSH Host for Windows can show a computer's screen two ways. By default it uses TightVNC, a VNC
server. With `OWNSCREEN=1` it also runs its own screen server: a small Remote Desktop (RDP) server made
for ZestSSH, which shows the screen of the person signed in at the computer and is reached through SSH
only, like everything the Host sets up.

## When to choose it

| | VNC (TightVNC, the default) | The Host's own screen server (`OWNSCREEN=1`) |
|---|---|---|
| What you see | The computer's console | The console: the person signed in at the computer |
| Protocol | VNC | RDP, inside TLS |
| Who can connect | An admin, through SSH, with an 8-character VNC password read through SSH | An admin, through SSH, with a one-time secret for each connection, read through SSH |
| Attended mode | TightVNC asks; its tray icon shows while the screen is seen | The Host asks with a box the person's own programs cannot answer, and shows a bar with Stop while the screen is seen |
| Input to elevated windows (an administrator's programs, Server Manager) | As TightVNC allows | Yes |
| Over slow networks | Good | Fine on a LAN or a good VPN; a screen that changes all over uses a lot (pictures are RemoteFX, H.264 is not in yet) |
| Nobody signed in at the computer | Shows the sign-in screen | Not running: it shows a person's screen, and waits for someone to sign in |

Choose the Host's own screen server where attended mode has to be a promise the person can rely on, or
where the 8-character VNC password is not enough for you. Keep VNC where computers often have nobody
signed in, or where the network is slow. You can have both: ZestSSH opens the Host's own screen server
where it is on.

Windows' own Remote Desktop (`RDP=1`) is a third way, for unattended computers only: it signs in to a
session of its own and never asks the person at the screen, so the Host refuses it in attended mode.

## Turning it on

```
msiexec /i ZestSSH-Host.msi /qn ADMINKEYS="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample admin@example.com" OWNSCREEN=1
```

Attended, with 45 seconds for the person to answer:

```
msiexec /i ZestSSH-Host.msi /qn ADMINKEYS="..." OWNSCREEN=1 MODE=attended OWNSCREENASK=45
```

| Property | What it does | Default |
|---|---|---|
| `OWNSCREEN` | `1` runs the Host's own screen server, as the service "ZestSSH Host screen" | `0` |
| `OWNSCREENASK` | Attended mode: seconds the person has to answer, 5 to 120 | `60` |
| `MODE` | `unattended` or `attended` (applies to VNC and the Host's own screen server alike) | `unattended` |

The other properties are as for the Host itself. A `CONFIG` file may say `"ownScreen": 1` and
`"ownScreenAsk": 45`. The program is always installed with the Host (in Program Files, which only
administrators change); the service is registered only with `OWNSCREEN=1`, and installing again without
it removes the service.

## How ZestSSH connects

Nothing about it is typed. On the computer's SSH host in ZestSSH, the host's menu, "Find its screen
(ZestSSH Host)" keeps the screen under that host. Then, every time the screen is opened, ZestSSH:

1. Signs in to the computer with SSH, as the SSH host says.
2. Reads the screen server's file, `C:\ProgramData\ZestSSH Host\rdp-connect.json`: its port, the SHA-256
   of its certificate (new every time the service starts) and a secret that is good for one connection.
3. Opens a tunnel through SSH to that port on 127.0.0.1. The server listens nowhere else.
4. Connects with TLS and takes no certificate but the one the file names. There is no question about
   the certificate: another one ends the connection before anything is sent.
5. Signs in with the one-time secret. The server writes the next secret as soon as one is used.

The secret is read fresh for every connection and kept only in memory for that moment: never in the
host's settings, a key, the device's secure storage or the log.

## Who can open it: administrators only

Only administrators and SYSTEM can read the screen server's file. So the account ZestSSH signs in as on
the SSH host must be an administrator on that computer: sign in with one of the admin keys the Host was
installed with (`ADMINKEYS`), or with a certificate from your team's authority for an administrator's
account. Another account is told "ZestSSH signs in to pc-01 with an account that is not an administrator
there" (ZS-1830), and nothing is sent to the screen server.

## Attended mode

With `MODE=attended`, a viewer that gave the right secret is shown nothing until the person at the
computer says yes:

- The computer shows a box: someone signed in through SSH as an administrator asks to see and control
  the screen. No is the default, and no answer within `OWNSCREENASK` seconds is No. Only a click on Yes
  allows it: no key answers Yes (the keyboard can say No), and for the first moment the box is there no
  click counts, so a key or a click meant for something else never lets a viewer in.
- Meanwhile ZestSSH says "Waiting for the person at the screen to say yes", and how long they have.
- After Yes, a bar at the top of their screen says that it is being viewed; a click on it stops the
  viewer at once. There is no time limit (`ATTENDLIMIT` is the VNC screen's): the bar's Stop is how the
  person ends a viewer.
- After No, nothing is asked for 30 seconds (an hour after three in ten minutes), and a try in that time
  is refused at once. ZestSSH says "The person at the computer said no, or did not answer in time"
  (ZS-1833) and does not try again by itself.

The box and the bar are drawn by a helper the Host starts in the person's session with Windows' UI
access. Their own programs can neither answer the box, nor click, hide or cover the bar. An
administrator's elevated programs can: attended mode is consent the person can rely on against their
own programs and against honest admins, not a control against an administrator of that computer.

## When it does not open

| What ZestSSH says | Code | What to do |
|---|---|---|
| The screen server is not running there | ZS-1829 | Install with `OWNSCREEN=1`, start "ZestSSH Host screen", or have someone signed in at the computer |
| The account is not an administrator there | ZS-1830 | Sign in to the SSH host with an admin key |
| Another certificate | ZS-1831 | Try again; if it repeats, something else listens on the Host's port (3390) |
| The one-time secret was refused | ZS-1832 | Try again: another viewer used it a moment before |
| The person said no, or did not answer | ZS-1833 | Ask them, then try again in a minute |
| No answer from the screen server | ZS-1834 | Try again; restart "ZestSSH Host screen" if it repeats |

## Good to know

- One viewer at a time. A second viewer waits its turn.
- Only programs of SYSTEM or of an administrator (with the Administrators group in effect) may hold a
  connection to the port: ZestSSH's comes through an administrator's SSH session. A connection from any
  other program, a standard account's or an administrator's own that is not elevated, is closed at once,
  before anything of it is read. A connection that has not signed in within 15 seconds is closed, and the
  next one is taken; so only an administrator's program could still keep viewers waiting.
- While Windows shows another desktop (a UAC prompt, the lock screen), the server sends nothing new until
  the person's desktop is back: ZestSSH shows the last picture.
- No clipboard, sound or file copy yet, and the screen's size is the computer's.
- The service's log is beside its file (`rdp-connect.json.log`) and is started anew past a megabyte.
- Removing the Host removes the service, its file and its log.
