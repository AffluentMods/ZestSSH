# Moving from SecureCRT to ZestSSH 6.0

ZestSSH 6.0 brings built-in migration tools for SecureCRT sessions, local serial consoles, and automation scripts (`crt.*` in JavaScript, TypeScript, JScript, and Python 3, plus a deterministic VBScript converter).

## Importing SecureCRT sessions

Open **Import hosts** and choose your SecureCRT XML export (`Tools > Export Settings`) or `.ini` session file. Click **Review SecureCRT import** to inspect warnings and opt-in controls before importing.

- **Supported session types:** SSH2, SSH1 (flagging Compatibility Mode if needed), Telnet, SFTP, FTPS, and Local Serial (COM / USB-UART settings saved in the session metadata).
- **Plain FTP safety:** Plain FTP sessions are never silently upgraded to FTPS. They stay excluded unless you explicitly enable them on the review sheet.
- **Passwords and logon actions:** Encrypted `Password V2` blobs are skipped and never decrypted. Logon-action `Send` lines following password keywords or colon prompts (`Password:`, `Passwort:`, `Enter PIN`, `assword:`, etc.) are masked so plaintext secrets are never imported into host notes or scripts.
- **Identity keys and `.vbs` buttons:** `Identity Filename` paths are stored only if you opt in on the review sheet (ZestSSH never reads or copies private key files automatically). `RUN_SCRIPT` button references to `.vbs` files are stored as references only.

## Local serial console

ZestSSH 6.0 includes a local serial console (on the **Hosts** page, the arrow beside **New host**, or the command palette) backed by native OS UART calls (Win32 `CreateFileW`/`SetCommState` on Windows, POSIX `termios` on macOS direct builds and Linux).

- **macOS App Store sandbox:** Sandboxed Mac App Store builds cannot open USB-UART devices; ZestSSH detects the sandbox and directs you to the direct-download macOS build.
- **Linux permissions:** If opening `/dev/ttyUSB*` or `/dev/ttyACM*` returns permission denied, add your user to the `dialout` group (`sudo usermod -aG dialout $USER`) and sign back in.
- **Routing isolation:** Local serial hosts never pass through SSH network detection, jump hosts, or proxies.

## Running SecureCRT scripts in ZestSSH

ZestSSH 6.0 runs SecureCRT-style `crt.*` scripts directly inside the QuickJS-ng sandbox across JavaScript, TypeScript, JScript, and Python 3:

- **Blocking waits:** `crt.Screen.WaitForString`, `WaitForStrings`, `ReadString`, `WaitForCursor` and `crt.Sleep` run synchronously from the script's perspective while Stop and the run time limit remain uncatchable.
- **Approval and safety gates:** what `crt.Screen.Send`, `SendKeys` and `SendSpecial` type and what `crt.Session.Connect` opens go through the same plan, limits and questions as every ZestSSH script. What the plan you approved showed is not asked about again; a dangerous command, and a key that edits the line (the cursor keys too), is. `SendSpecial` knows the cursor keys, Home and End; a break signal is refused.
- **Connecting:** `crt.Session.Connect` opens hosts you saved. `/ACCEPTHOSTKEYS`, `/PASSWORD` and unknown `/` switches are refused, and so are a user (`/L`) or a port (`/P`) other than the saved host's, and a name that several saved hosts have. `crt.Session.Disconnect` closes only a session the script opened itself.
- **The open terminal:** a script started from the button bar, or by an alert, has the session it was started in as `crt.Screen`, with the text and the cursor that are on it; one started from **Scripts** or the command palette opens its own with `crt.Session.Connect`. One session runs one script at a time: a second one is refused until the first has ended.
- **Dialogs:** `crt.Dialog.MessageBox` and `crt.Dialog.Prompt` ask you, in a script you started yourself in the app. Enter answers a message box's default button (256 or 512 makes it the second or the third); a number that asks for a button, an icon or a default there is none of, or for anything else, is refused. The run's time limit stands still while they wait, and what you type into a password prompt is not shown and not recorded. A script started by an AI app, by an alert or on a schedule has nobody to ask, so its dialogs are refused.
- **Not there:** `crt.Dialog.FileOpenDialog`, `crt.Clipboard`, `crt.Window`, `crt.Session.Log` to a file, Python `open()` and `Scripting.FileSystemObject` are refused with an error that says so. A script reads and writes no files on your computer.
- **Python:** a script does what Python 3.12 does, with `re`, `json`, `csv`, `time`, `datetime`, `math`, `string` and parts of `sys` and `os`, or it is refused with the line: before it starts where the text shows it, otherwise when it gets there. Generators, `async`, `match`, `bytes`, `input()` (use `crt.Dialog.Prompt`) and `zest.*` are among what is refused.
- **The end of a run:** when the session is lost during a `crt.Screen` wait, after `crt.Quit`, when you press Stop and when the time is up, the script ends there: nothing in it can catch that and go on.

## Converting legacy VBScript (`.vbs`)

Open **Convert VBScript** on the **Scripts** page (also with no scripts saved, and in the editor when you paste VBScript into it), or use the standalone offline HTML converter at `docs/scripting/vbscript-converter-web.html`.

- It converts to JavaScript, TypeScript or Python 3, and **Use in script editor** opens the result there.
- The converted script does what VBScript does: how it compares, rounds and writes numbers, `ByRef`, `Exit For` and `Exit Do`, `Select Case`, arrays, `Scripting.Dictionary`. The helpers this needs are written at its top. SecureCRT's names are found in any case (`crt.screen.send`), and `Sub Main` runs by itself.
- What is not certain is refused, with the line and what to write instead: `On Error`, `Execute` and `Eval`, `Class`, `New RegExp`, `GetObject`, `WScript`, other `CreateObject` objects, dates and times (`Now`, `Date`, `Timer`), `Rnd`, `TypeName`, `Null`, arrays of more than one dimension, `ReDim` of a fixed array, a SecureCRT member ZestSSH does not have, constants and functions the converter does not know, and lines whose meaning depends on the order things run in.
- Numbers are read and written with a point (`1.5`), whatever region the PC is set to. A text whose meaning depends on that (`"1,000"`, `"$5"`) stops the script where VBScript would take it for a number.
- A script that uses `Scripting.FileSystemObject` is converted, and says at its top that ZestSSH stops it at the first file.
