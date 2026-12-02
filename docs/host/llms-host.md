<!-- Draft section for docs.zestssh.com/llms.txt (5.0, the ZestSSH Host, steps 6.1 to 6.3), to be moved
there. -->

## The ZestSSH Host (ZestSSH 5.0)

- The ZestSSH Host is a small install for the computers you manage, so that ZestSSH opens each one's
  screen through SSH alone: no screen port is open to the network, and nothing is typed but the host.
  Windows (an MSI, for Intune or Group Policy) and Linux (.deb and .rpm) now; macOS later.
- What may sign in: your admins' public keys, or your team's SSH certificate authority with the
  principals each account accepts. SSH passwords are off where the Host brings SSH: on Windows where it
  adds or starts OpenSSH Server (KEYSONLY=auto, the default; 0 or 1 to choose), on Linux unless
  KEYS_ONLY=0. Where SSH was already in use on Windows, passwords stay as they were. Never without a way
  in: the Windows install is refused with no admin key and no CA; the Linux package installs but changes
  nothing in sshd until host.conf names an admin key or a CA ("ZestSSH Host is installed but not
  configured", also in zestssh-host status), and its configure refuses keys only where sshd would take
  none of the admin keys and no certificate of the CA.
- Windows: OpenSSH Server (Windows' own) and TightVNC Server on 127.0.0.1 only, with a random VNC
  password only administrators can read; ZestSSH reads it through SSH. Windows' own Remote Desktop can
  be offered beside it (RDP=1), through SSH only: it listens on every network and Windows Firewall keeps
  it to SSH, so it is refused where the firewall is off for a network or lets port 3389 in, and refused
  with attended mode (Remote Desktop asks nobody and has no time limit); installed again without it,
  Remote Desktop the Host turned on is turned off.
- Windows, the Host's own screen server (OWNSCREEN=1): an RDP server made for ZestSSH, on 127.0.0.1
  only, under TLS with a certificate made at each start, letting in a viewer with a secret good for one
  connection. The port, the certificate's SHA-256 and the secret are in a file only administrators read
  (C:\ProgramData\ZestSSH Host\rdp-connect.json); ZestSSH reads it through SSH before every
  connection, takes no other certificate and keeps nothing of it. The SSH account must be an
  administrator. Attended (MODE=attended, OWNSCREENASK seconds, 60 by default): the person is asked with
  a box their own programs cannot answer, and a bar with Stop shows while the screen is viewed. It is the
  way to Remote Desktop in attended mode.
- Linux: the distribution's sshd, and the signed-in account's own VNC server (x11vnc on X11, wayvnc on
  a wlroots Wayland desktop) on a Unix socket in ~/.zestssh-host (0700): no TCP port, no VNC password
  (the folder is the lock). GNOME's and KDE's Wayland and the login screen are not covered yet.
- Attended mode (MODE=attended): the person at the computer is asked first, with who asks, and no
  answer in 30 seconds is Deny. A mark with Stop shows while the screen is seen on Linux, and on Windows
  only with the Host's own screen server (its on-screen bar); the Windows VNC route sets up no mark of its
  own. A VNC connection ends at the time limit (ATTENDLIMIT on Windows, ATTEND_LIMIT on Linux; minutes, 1 to
  1440, 60 by default); with the Host's own screen server there is no time limit, and the person ends a viewer
  with the bar's Stop. It is consent for honest admins, not a control against someone who can sign in as that
  account or as an admin.
- In ZestSSH: on the computer's SSH host, the host's menu, "Find its screen (ZestSSH Host)". ZestSSH
  reads the Host's host.json through SSH and keeps the screen as a screen of that host; it never follows
  a screen the file names on another address or in another place.
- What is logged: the Host's own log (Windows %ProgramData%\ZestSSH Host\host.log; Linux the journal,
  tag zestssh-host), sshd's sign-ins, and each attended question and its answer. Nothing of what the
  screen shows is logged.
