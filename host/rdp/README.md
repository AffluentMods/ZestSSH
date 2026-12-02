# zestssh-host-rdp: the ZestSSH Host's own screen server (version B, RDP)

The Host's MSI installs it with the Host and runs it as the service "ZestSSH Host screen" where IT turns it
on (`OWNSCREEN=1`; docs/host/zestssh-host-own-screen.md). Windows only so far.

What it is for: a computer's screen opened in ZestSSH through SSH only, with no VNC server and no
Remote Desktop turned on. IronRDP's server speaks the protocol; what it shows and what it puts in are
this crate's.

## How it is put together

- A **service** (SYSTEM, session 0) takes the connection: it listens on 127.0.0.1 only, under TLS with a
  certificate made at each start, and lets in a viewer that gives a one-time secret. The port, the
  certificate's SHA-256 and the secret are in a file only administrators and SYSTEM may read; ZestSSH
  reads it through SSH before every connection, and reaches the port through an SSH tunnel.
- A **helper** in the person's session (as that person, with UI access) captures the screen (DXGI) and
  puts input in (SendInput). The two talk over named pipes made for SYSTEM and that account alone.
- **Attended**: a viewer that gave the secret is sent the screen only once the person said Yes to a box
  the helper draws; while a viewer is there a mark is on the screen, and a click on it stops the viewer.

Where to read: `src/lib.rs` names each module; each module's first comment says what it holds and why.
`docs/host/zestssh-host-own-screen.md` says what the server is for the people who install it, and
`.cargo/audit.toml` names the one advisory `cargo audit` is told to pass over, and why.

## The program's modes

`src/main.rs` lists them with their arguments. In short:

| Mode | What it is |
|---|---|
| `service <port> <file> [attended [seconds]]` | The service: starts the helper, serves viewers one after another |
| `supervise ...` | `service`, started again whenever it ends |
| `winservice ...` | The same as a Windows service of its own (what the service control manager runs) |
| `helper ...` | The helper, started by the service only |
| `probe [x y [clsid]]` | The split without RDP, for the test VM |
| (a port alone) | One process, capture and input in this session: a test VM's only |

Never run it on a computer whose screen is not a test's: it shows and drives that screen.

## Building and testing

The toolchain is pinned (`rust-toolchain.toml`); run cargo from this folder.

```
cargo test                                  # the unit and integration tests (no screen is captured)
cargo build --release --bins --examples     # the program and the probe client
bash fuzz/run.sh build                      # the two fuzz targets
bash fuzz/run.sh run helper_link 300        # fuzz one for 300 seconds (also: server_connection)
cargo audit                                 # known advisories (.cargo/audit.toml names the one allowed)
```

The test that matters most runs on a Hyper-V test VM, as the person signed in there, through PowerShell
Direct (nothing is typed into the VM; it attaches the account's own session to the console and puts it
back):

```
tool\host\test_rdp_split_vm.ps1 -VmName <VM> -Account <test account> -PasswordFile <its password file>
```

It copies the release program and the probe client into the VM and checks the whole thing there: who
runs what, TLS and the secret, a second viewer, a silent connection, a desktop switch and a real UAC
prompt, what a changing screen costs, the whole way through SSH, the supervised and the Windows service
modes, and attended mode with everything a program of the person's own can try against the question and
the mark. Run it more than once where a change has timing in it.

## What is not done

Linux; clipboard, sound, resize, more than one screen; H.264 (the server sends RemoteFX pictures:
megabytes a second when the whole screen changes). The server takes one connection at a time and gives
each 15 seconds to sign in; only programs of SYSTEM or of an administrator with the full token may hold
one (peer.rs: ZestSSH's comes through an administrator's SSH session), any other is closed at once. An
administrator's own program can still keep viewers waiting.
