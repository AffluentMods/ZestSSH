# The same ZestSSH on every device (5.0)

<!-- Draft for docs.zestssh.com and the 5.0 release notes (the platform parity audit of November 2026,
and its fixes). The labels in quotes are the app's English, word for word. Demo data only.
The llms.txt section is at the end. -->

ZestSSH 5.0 closes the gaps the platform audit found between computers, phones and tablets. What changes
for you, by device:

## Tablets (the large screen)

- **Settings** shows what works on a tablet and nothing that does not: no "Lock when the computer
  locks", no update switch where the store keeps the app up to date, the hardware-backed vault switch
  (the tablet's Keystore or Secure Enclave), and no computer's disk-encryption note.
- **Session logs**: Browse logs (share or delete them), as on a phone, in place of a folder no file
  manager opens.
- **Keyboard and mouse** opens the phone's keyboard page: the keys row, the volume keys, keyboard
  incognito, the compact keyboard, and Option as Meta on an iPad.
- **Volume keys** page the terminal (Page Up, Page Down) on an Android tablet, where Settings turns them
  on.
- **A finger's menu on a terminal** has Share and "Save as snippet" for what is selected, and the
  clipboard history, as the phone's terminal menu has.
- **tmux panes** take the Copy and Paste keys you set in Settings.
- **Keys**: "On a security key" in the New menu makes a key on a FIDO2 security key, where the tablet
  can reach one (an iPad cannot: it is not offered there).
- **The tab menu** no longer shows "Detach to new window", which did nothing.

## Phones

- **Keys**: "Generate certificate" (signed with your CA key) and "Import certificate", under your keys.
- **Files (SFTP)** opens the two panes, this device and the host, one above the other, as an FTPS host's
  files did: permissions, search, preview, sync, bookmarks and archives with them. "Upload" in the host's
  pane picks files from the system's picker.

## iPhone and iPad

- **Upload** (Files, and the terminal's Send to the server) asks "Choose a photo" or "Choose a file",
  so photos can be uploaded.
- **Shortcuts** has "Run Workflow" and "Run Command on Several Hosts" beside Run SSH Command, Run SSH
  Snippet and Connect via SSH, each asked about in ZestSSH before it runs, as every link is.
- **The app icon's shortcuts**: your recent hosts, then "New host", "Import SSH config" and "Snippets"
  in the places left.

## Computers

- **Google Drive** can be a backup place (Settings, Backups and data, Backup places), signed in through
  the browser as Drive sync is.
- **Linux**: a copy installed from the ZestSSH apt or dnf repository is told that its package manager
  updates it (sudo apt upgrade, or sudo dnf upgrade).

## Every device

- **The automation wizard's last step** shows your device's own ways to use the link: MacroDroid,
  Tasker and ADB on Android; a Shortcuts card on an iPhone or iPad; on a computer the command line that
  opens it ("Command line": Start-Process on Windows, open on a Mac, xdg-open on Linux).

---

<!-- Draft section for docs.zestssh.com/llms.txt, to be moved there. -->

## The same features on every device (ZestSSH 5.0)

- Tablets in the large-screen layout have the phone's touch settings (keys row, volume keys as Page Up
  and Down on Android, keyboard incognito, the compact keyboard, Option as Meta on iPad), Browse logs,
  the hardware-backed vault switch, a terminal finger menu with Share, Save as snippet and the clipboard
  history, and making a key on a FIDO2 security key where the device can reach one.
- Phones sign and import SSH certificates on the Keys page, and open SFTP in two panes (this device and
  the host).
- iPhone and iPad: upload from Photos; Shortcuts actions Run SSH Command, Run SSH Snippet, Connect via
  SSH, Run Workflow and Run Command on Several Hosts (each opens a zestssh:// link the person confirms in
  ZestSSH; the API key is a parameter); app icon shortcuts for recent hosts and New host, Import SSH
  config and Snippets.
- Computers can keep backups in Google Drive. A Linux copy from the ZestSSH apt or dnf repository is
  updated by the package manager.
