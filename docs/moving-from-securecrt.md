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
- **Approval and safety gates:** `crt.Screen.Send`, `SendSpecial`, and `crt.Session.Connect` go through ZestSSH's plan and approval gates. `/ACCEPTHOSTKEYS`, `/PASSWORD`, `/P`, and unknown `/` switches in `crt.Session.Connect` are refused.
- **The open terminal:** a script started from the button bar, or by an alert, has the session it was started in as `crt.Screen`; one started from **Scripts** or the command palette opens its own with `crt.Session.Connect`, to a host you saved.
- **Not in 6.0:** `crt.Dialog.*`, `crt.Clipboard`, `crt.Session.Log` to a file, Python `open()` and `Scripting.FileSystemObject` are refused with an error that says so. A script reads and writes no files on your computer.
- **Connection drop:** If a session disconnects during a `crt.Screen` wait, the script terminates immediately with `SessionDisconnected`.

## Converting legacy VBScript (`.vbs`)

Open **Scripts -> Convert VBScript** (or use the standalone offline HTML converter at `docs/scripting/vbscript-converter-web.html`).

- Converts supported SecureCRT VBScript into JavaScript, TypeScript, or Python 3 and loads the result directly into the script editor when you click **Use in script editor**.
- Unsupported constructs (`On Error`, `Eval`/`Execute`, `Class`, `GetObject`, `New RegExp`, `WScript.*`, disallowed `CreateObject` ProgIDs, or unmapped builtins) are refused with exact line numbers and migration hints rather than producing broken output.
