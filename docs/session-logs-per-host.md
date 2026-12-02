# Session logs per host and group

<!-- Draft for docs.zestssh.com (5.0). Demo data only. The release pass moves it into
features/productivity/session-logs.md. -->

A host, or a group of hosts, can have a session log setting of its own. It decides whether that host's
sessions are written to a file on this device, what the files are called, whether the log keeps the text
as it was shown or the raw output, whether a new file starts each day, and a text written as the session
connects and as it ends.

A host's own setting beats its group's, which beats **Log every session to a file** in **Settings >
Terminal and SSH**. A host or group left on **As its group or Settings say** (**As Settings say** for a
group) passes the choice on.

## Setting it up

- **A host:** edit the host, open **Advanced**, and find **Session log**.
- **A group:** edit the group and choose **Edit** beside **Session log**.

| Setting | What it does |
|---|---|
| **Logging** | **Log to a file**, **Don't log**, or as the group or Settings say. **Don't log** on a host stops its sessions being logged even where Settings logs every session. |
| **File name** | A template, `{label}_{date}_{time}` by default (the name the app-wide log has always used). Placeholders: `{host}` (the address), `{label}` (the host's name), `{user}`, `{date}` (`2026-11-24`), `{time}` (`09-05-07`), `{session}` (the tab's name). `.log` is added. |
| **What the log keeps** | **The text as shown** (as before: colours and cursor movement taken out), or **Raw output, escape codes kept**: the bytes as the host sent them, which `cat` in a terminal plays back. A raw log takes no timestamps. |
| **A new file each day** | In a long session, the first output after midnight starts a new file. The old file ends with `=== Continued in: <name> ===`, the new one starts with a header and `Continued from: <name>`. A template without `{date}` gets the date added to the new file's name. |
| **Timestamp each line** | As in Settings, for a plain log. |
| **Text written on connect / on disconnect** | Written into the log on lines of their own, after the header as the session connects (and connects again) and before the closing line as it ends. The placeholders above work here, and `{timestamp}` (`2026-11-24 09:05:07`); `{date}` and `{time}` are the moment the text is written. |
| **Folder on this device** | On a computer: the folder this host's or group's logs go in. Not synced. |

### File names are always in the folder

Host names and labels can come from anywhere (a sync, an import, a team), so a name is never trusted as a
path. Whatever a template or a value holds, the file is one name in the chosen folder: path separators,
`:` and the other characters a system refuses become `_`, `..` becomes `_`, leading dots and spaces go,
characters that reverse the direction of the text are taken out, a Windows device name (`CON`, `NUL`,
`COM1` and so on) gets a `_` in front, and each value is cut at 60 characters. A template with an
unknown placeholder is refused by the form; one that arrives that way from elsewhere names its files as
the default does.

Two sessions whose files would have the same name (two sessions to one host in the same second, or a
template without the time) each get a file of their own: the second is `name (2).log`.

## Pause and resume

While a session writes a log, a **Log** chip shows beside the session's name on a computer, and a strip
under the toolbar on a phone. **Pause the session log** in the session menu (a computer) or the terminal
menu (a phone), the chip, or the strip's **Pause** stops writing the session's output; the log says
`=== Paused: <time> ===`, and the chip reads **Log paused**. **Resume** writes again after
`=== Resumed: <time> ===`. A paused log stays paused when the session reconnects.

## What is and is not written

Only what the host sends is written: nothing you type goes in by itself. A password typed at a prompt
that does not show it is not in the log. What a host echoes back is output, and is. The session keeps
running while the app is locked, and so does its log.

## Sync

The setting travels with the host or group in your Tree, to your other devices, like logon actions: a host
or group that never had one travels exactly as before (older versions see no change), and one taken away
travels as **As its group or Settings say**. The folder does not travel: a folder is a path on one device.
Each device writes to the folder chosen there for that host or group, or else to the folder in Settings.

## Phones

A phone keeps every log in the app's own folder, where **Settings > Terminal and SSH > Session logs**
lists them, with Share and Delete. There is no folder to choose for a host or group on a phone.

## Team hosts

A team's own logging is the vault's **Session logs** (**Team session logs**): a session to a host in a
vault that logs sessions is logged for the team whatever you choose, and pausing your own log does not
pause the team's. Your session log setting on a team host or group is yours, on this device only: it is
not in the team's record, does not reach your teammates, and does not sync to your other devices. A team
has no rule that forbids your own log.
