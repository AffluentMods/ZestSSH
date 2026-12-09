# The ZestSSH Host

What makes a computer's screen reachable from ZestSSH through SSH only (5.0, step 6).

- Design: `docs/host/zestssh-host-design.md`. For IT: `docs/host/zestssh-host-windows.md`.
- Windows, version A: `windows/ZestSSHHost.ps1` (install, uninstall, status), `windows/ZestSSHHost.wxs`
  (the MSI), `windows/build.ps1` (fetches TightVNC Server's MSI, pinned by SHA-256 and signer, and
  builds the Host's MSI with WiX 5; unsigned).
- Tested on a Hyper-V test VM with `tool/host/test_windows_host_vm.ps1` (never this PC's own Windows).
- Linux, version A: `linux/zestssh-host` (configure, unconfigure, status, and the account's VNC server
  on its Unix socket), `linux/host.conf`, `linux/zestssh-host-vnc.desktop` (started at sign-in),
  `linux/build.sh` (the .deb and the .rpm, as an ordinary user). For IT: `docs/host/zestssh-host-linux.md`.
- Tested in WSL as an ordinary user with `tool/host/test_linux_host_wsl.sh` (no root, nothing installed).
