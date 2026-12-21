#!/bin/bash
# Tests the ZestSSH Host for Linux (host/linux) in WSL, as an ordinary user: no root, nothing installed,
# nothing of the account's own touched. Everything is under ~/zest-host-test:
#
# - the .deb and the .rpm built, and what is in them read back;
# - configure and unconfigure against a folder that stands for / (ZESTSSH_HOST_ROOT), checked by an sshd
#   of the test's own (127.0.0.1:2279) that includes the Host's drop-in: an admin key signs in, the team
#   CA's certificate signs in for its principal and not for another, passwords are off; a setting sshd
#   would refuse leaves everything as it was;
# - the VNC server: x11vnc and Xvfb from Ubuntu's archive, unpacked (apt-get download, dpkg-deb -x),
#   started by `zestssh-host vnc` on its socket, and the RFB handshake read through SSH (a forward to
#   the remote Unix socket, as ZestSSH's direct-streamlocal): security None only, the screen's size;
# - wayvnc's command line, with a stand-in for wayvnc (no wlroots desktop here);
# - not configured: the package's host.conf as it comes changes nothing, and keys only is refused where
#   no admin key or CA would work.
#
# Run: wsl -d Ubuntu -- bash tool/host/test_linux_host_wsl.sh   (from the repository)
# Two runs at once: give each its own ZEST_HOST_TEST_DIR, ZEST_HOST_TEST_PORT and ZEST_HOST_TEST_DISPLAY.
#
# The package installed for real (root, in a throwaway chroot under /var/tmp; nothing of WSL's own
# sshd or accounts is touched): wsl -d Ubuntu -u root -- bash tool/host/test_linux_host_wsl.sh --installed
set -u

repo="$(cd "$(dirname "$0")/../.." && pwd)"
host="$repo/host/linux"
t="${ZEST_HOST_TEST_DIR:-$HOME/zest-host-test}"
pkgs="$t/pkgs"
run="$t/run"
R="$run/root"
me="$(id -un)"
port="${ZEST_HOST_TEST_PORT:-2279}"
display="${ZEST_HOST_TEST_DISPLAY:-97}"
pass=0
fail=0
pids=()

check() {
  if eval "$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1"; fi
}

# ── --installed: the .deb installed for real, in a chroot (root) ──
# An sshd that admits passwords and has no key for the account (the admin who reaches the machine by
# password alone). Installing with host.conf as the package brings it leaves sshd as it was; a key in
# host.conf and configure turn passwords off and the key signs in; keys only with no key that works is
# refused. The chroot is debootstrapped once (cached as a tar) and unpacked fresh for each run.
installed_inner() {
  set -u
  local c="$1" deb="$2" iport="$3" pw rc out before after
  pass=0; fail=0
  pw="$(head -c 18 /dev/urandom | base64 | tr -d '/+=')"
  mount -t proc proc "$c/proc"
  mkdir -p "$c/run/sshd"
  inr() { chroot "$c" "$@"; }
  sshd_start() {
    [ -f "$c/run/zest-sshd.pid" ] && kill "$(cat "$c/run/zest-sshd.pid")" 2>/dev/null && sleep 0.5
    inr /usr/sbin/sshd -p "$iport" -o ListenAddress=127.0.0.1 -o PidFile=/run/zest-sshd.pid -E /var/log/zest-sshd.log
    for i in $(seq 1 20); do (echo >/dev/tcp/127.0.0.1/"$iport") 2>/dev/null && break; sleep 0.25; done
  }
  opts="-p $iport -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5"
  # (The password through ssh's own askpass: no terminal in the chroot, and never on a command line.)
  printf '#!/bin/sh\nprintf "%%s\\n" "$ZEST_TEST_PW"\n' >"$c/root/askpass"
  chmod 700 "$c/root/askpass"
  by_password() {
    ZEST_TEST_PW="$pw" SSH_ASKPASS=/root/askpass SSH_ASKPASS_REQUIRE=force DISPLAY=none chroot "$c" ssh $opts \
      -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 \
      demo@127.0.0.1 true </dev/null 2>/dev/null
  }
  by_key() { inr ssh $opts -o BatchMode=yes -o IdentitiesOnly=yes -i /root/admin demo@127.0.0.1 true 2>/dev/null; }
  ssh_files() { (cd "$c/etc/ssh" && find . -type f | sort | xargs sha256sum); }

  # The account reached by password only, and the journal as the Host writes to it (a stand-in logger).
  inr useradd -m -s /bin/bash demo
  printf 'demo:%s\n' "$pw" | inr chpasswd
  mkdir -p "$c/usr/local/bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>/var/log/zest-logger.log\n' >"$c/usr/local/bin/logger"
  chmod 755 "$c/usr/local/bin/logger"
  inr ssh-keygen -q -t ed25519 -N '' -f /root/admin -C admin@example.test
  sshd_start
  check "installed: before the package, the password signs in" "by_password"

  before="$(ssh_files)"
  cp "$deb" "$c/tmp/zestssh-host.deb"
  out="$(inr dpkg -i /tmp/zestssh-host.deb 2>&1)"; rc=$?
  printf '%s\n' "$out" | sed 's/^/     dpkg: /' | grep -v 'Selecting\|Reading database\|Preparing\|Unpacking\|Setting up' | head -n 5
  check "installed with host.conf as it comes: dpkg succeeds" "[ $rc -eq 0 ] && inr dpkg -s zestssh-host >/dev/null 2>&1"
  check "and says it is installed but not configured" \
    "printf '%s' \"\$out\" | grep -qF 'ZestSSH Host is installed but not configured: add admin keys or a CA to /etc/zestssh-host/host.conf, then run zestssh-host configure'"
  check "and logs it" "grep -qF 'ZestSSH Host is installed but not configured' '$c/var/log/zest-logger.log'"
  check "and says nothing failed" "! printf '%s' \"\$out\" | grep -q 'did not finish'"
  after="$(ssh_files)"
  check "sshd's files are as they were (no drop-in)" "[ \"\$before\" = \"\$after\" ] && [ ! -e '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf' ]"
  check "nothing else written (no host.json, no state)" "[ ! -e '$c/etc/zestssh-host/host.json' ] && [ ! -e '$c/var/lib/zestssh-host/state' ]"
  check "zestssh-host status says not configured" "inr zestssh-host status | grep -q '^not configured: ZestSSH Host is installed but not configured'"
  sshd_start
  check "sshd started again: the password still signs in" "by_password"

  # Keys only with keys sshd would not take (its AuthorizedKeysFile is elsewhere): refused.
  printf 'AuthorizedKeysFile /etc/ssh/keys-elsewhere/%%u\n' >"$c/etc/ssh/sshd_config.d/01-zest-test-keys-elsewhere.conf"
  printf 'ADMIN_ACCOUNT=demo\nADMIN_KEY=%s\nKEYS_ONLY=1\n' "$(cat "$c/root/admin.pub")" >"$c/etc/zestssh-host/host.conf"
  out="$(inr zestssh-host configure 2>&1)"; rc=$?
  check "keys only with a key sshd would not take: refused, and says why" \
    "[ $rc -eq 1 ] && printf '%s' \"\$out\" | grep -q 'keys only (KEYS_ONLY=1) refused' && printf '%s' \"\$out\" | grep -q 'AuthorizedKeysFile'"
  check "and nothing changed: no drop-in, no key written" \
    "[ ! -e '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf' ] && ! grep -qs 'zestssh-host\$' '$c/home/demo/.ssh/authorized_keys'"
  rm -f "$c/etc/ssh/sshd_config.d/01-zest-test-keys-elsewhere.conf"
  sshd_start
  check "and the password still signs in" "by_password"

  # Keys only with no key and no CA: refused (not configured, nothing changed).
  printf 'ADMIN_ACCOUNT=demo\nKEYS_ONLY=1\n' >"$c/etc/zestssh-host/host.conf"
  inr zestssh-host configure >/dev/null 2>&1; rc=$?
  check "keys only with no key and no CA: refused (exit 3), sshd as it was" \
    "[ $rc -eq 3 ] && [ ! -e '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf' ]"

  # A key in host.conf: keys only, and the key signs in.
  printf 'ADMIN_ACCOUNT=demo\nADMIN_KEY=%s\nKEYS_ONLY=1\n' "$(cat "$c/root/admin.pub")" >"$c/etc/zestssh-host/host.conf"
  out="$(inr zestssh-host configure 2>&1)"; rc=$?
  check "a key in host.conf: configure succeeds" "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -q 'admin keys 1 for demo, CA none, keys only 1'"
  check "passwords off in the drop-in" "grep -qx 'PasswordAuthentication no' '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf'"
  check "zestssh-host status says configured" "inr zestssh-host status | grep -q '^configured: host.json'"
  sshd_start
  check "the key signs in" "by_key"
  check "the password no longer does" "! by_password"

  # Configured, then the key taken out of host.conf: refused, and the key still signs in.
  printf 'ADMIN_ACCOUNT=demo\nKEYS_ONLY=1\n' >"$c/etc/zestssh-host/host.conf"
  out="$(inr zestssh-host configure 2>&1)"; rc=$?
  check "configured, then keys only with no key: refused, nothing changed" \
    "[ $rc -eq 1 ] && printf '%s' \"\$out\" | grep -q 'nothing changed' && grep -qx 'PasswordAuthentication no' '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf'"
  sshd_start
  check "and the key still signs in" "by_key"

  # Removed: sshd as it was, the password signs in again.
  inr dpkg -r zestssh-host >/dev/null 2>&1
  sshd_start
  check "removed: the drop-in goes, the password signs in again" \
    "[ ! -e '$c/etc/ssh/sshd_config.d/05-zestssh-host.conf' ] && by_password"
  kill "$(cat "$c/run/zest-sshd.pid")" 2>/dev/null
  umount "$c/proc"
  echo "$pass passed, $fail failed"
  [ "$fail" -eq 0 ]
}

if [ "${1:-}" = --installed ]; then
  [ "$(id -u)" -eq 0 ] || { echo "--installed runs as root: wsl -d Ubuntu -u root -- bash tool/host/test_linux_host_wsl.sh --installed"; exit 2; }
  base="${ZEST_HOST_CHROOT_BASE:-/var/tmp/zest-host-chroot-base.tar}"
  c="${ZEST_HOST_CHROOT:-/var/tmp/zest-host-chroot}"
  iport="${ZEST_HOST_TEST_PORT:-2278}"
  if [ ! -f "$base" ]; then
    suite="$(. /etc/os-release && echo "$VERSION_CODENAME")"
    build="$c.base"
    rm -rf "$build"
    echo "     debootstrap $suite (once)"
    debootstrap --variant=minbase --components=main,universe \
      --include=openssh-server,openssh-client,python3,x11vnc,util-linux,passwd \
      "$suite" "$build" http://archive.ubuntu.com/ubuntu >"$c.debootstrap.log" 2>&1 || { echo "debootstrap failed: $c.debootstrap.log"; exit 1; }
    tar -C "$build" -cf "$base" . && rm -rf "$build"
  fi
  [ -n "$c" ] && [ "$c" != / ] || exit 1
  rm -rf "$c" && mkdir -p "$c" && tar -C "$c" -xf "$base"
  printf '#!/bin/sh\nexit 101\n' >"$c/usr/sbin/policy-rc.d" && chmod 755 "$c/usr/sbin/policy-rc.d"
  out="$(mktemp -d)"
  "$host/build.sh" "$out" >/dev/null 2>&1 || { echo "build failed"; exit 1; }
  ver="$(sed -n "s/^VERSION='\(.*\)'\$/\1/p" "$host/zestssh-host")"
  export -f installed_inner check
  # (A mount namespace of its own: the chroot's /proc goes with it, whatever happens.)
  unshare --mount --propagation private bash -c 'installed_inner "$@"' sh "$c" "$out/zestssh-host_${ver}_all.deb" "$iport"
  rc=$?
  rm -rf "$out"
  # (Nothing is mounted in it outside the namespace; it is removed only if that is so.)
  grep -q " $c/" /proc/mounts || rm -rf "$c"
  exit $rc
fi

cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  wait 2>/dev/null
  # Whatever a run left (a server it started, the test's sshd), and only the test's own: by its folder.
  pkill -KILL -u "$(id -u)" -f "$run/" 2>/dev/null
}
trap cleanup EXIT

pkill -KILL -u "$(id -u)" -f "$run/" 2>/dev/null
sleep 0.5
rm -rf "$run"
mkdir -p "$run" "$R/etc/ssh/sshd_config.d" "$R/etc/zestssh-host" "$R/home/$me/.ssh" "$pkgs"
chmod 700 "$run"

# ── The packages ──
out="$run/out"
"$host/build.sh" "$out" >/dev/null 2>"$run/build.err"
ver="$(sed -n "s/^VERSION='\(.*\)'\$/\1/p" "$host/zestssh-host")"
deb="$out/zestssh-host_${ver}_all.deb"
rpm="$out/zestssh-host-${ver}-1.noarch.rpm"
check "the .deb is built" "[ -f '$deb' ]"
check "the .rpm is built" "[ -f '$rpm' ]"
check "the .deb holds the script, the settings and the autostart entry" \
  "dpkg-deb -c '$deb' | grep -q './usr/bin/zestssh-host' && dpkg-deb -c '$deb' | grep -q './etc/zestssh-host/host.conf' && dpkg-deb -c '$deb' | grep -q './etc/xdg/autostart/zestssh-host-vnc.desktop'"
check "the .deb's files are root's, its script executable" \
  "dpkg-deb -c '$deb' | grep './usr/bin/zestssh-host' | grep -q '^-rwxr-xr-x root/root'"
check "the .deb needs sshd and a VNC server, and keeps host.conf as the admin's" \
  "dpkg-deb -f '$deb' Depends | grep -q 'openssh-server' && dpkg-deb -f '$deb' Depends | grep -q 'x11vnc | wayvnc' && dpkg-deb -I '$deb' conffiles | grep -q '/etc/zestssh-host/host.conf'"
check "the .deb configures as it is installed and unconfigures as it is removed" \
  "dpkg-deb -I '$deb' postinst | grep -q 'zestssh-host configure' && dpkg-deb -I '$deb' prerm | grep -q 'zestssh-host unconfigure'"
check "the .rpm holds the same files, host.conf a config file" \
  "rpm -qlp '$rpm' 2>/dev/null | grep -q '^/usr/bin/zestssh-host\$' && rpm -qcp '$rpm' 2>/dev/null | grep -q '^/etc/zestssh-host/host.conf\$'"
check "the .rpm needs sshd and a VNC server, and unconfigures only as it is removed" \
  "rpm -qp --requires '$rpm' 2>/dev/null | grep -q 'openssh-server' && rpm -qp --requires '$rpm' 2>/dev/null | grep -q '(x11vnc or wayvnc)' && rpm -qp --scripts '$rpm' 2>/dev/null | grep -q 'if \[ \$1 -eq 0 \]; then /usr/bin/zestssh-host unconfigure'"

# The script as the package has it.
mkdir -p "$run/deb" && dpkg-deb -x "$deb" "$run/deb"
zh="$run/deb/usr/bin/zestssh-host"
export ZESTSSH_HOST_ROOT="$R"
export ZESTSSH_HOST_SSHD_CONFIG="$run/sshd_config"

# ── Keys, a CA, an sshd of the test's own ──
ssh-keygen -q -t ed25519 -N '' -f "$run/admin" -C admin@example.test
ssh-keygen -q -t ed25519 -N '' -f "$run/ca" -C ca@example.test
ssh-keygen -q -t ed25519 -N '' -f "$run/teammate" -C teammate@example.test
ssh-keygen -q -t ed25519 -N '' -f "$run/hostkey"
ssh-keygen -q -s "$run/ca" -I teammate -n ops -V +10m "$run/teammate.pub"
ssh-keygen -q -t ed25519 -N '' -f "$run/stranger" -C stranger@example.test
ssh-keygen -q -s "$run/ca" -I stranger -n finance -V +10m "$run/stranger.pub"
# The account's own line, which the Host must leave as it is.
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwnLineOfTheAccountsOwn0000000000000000000 own@example.test" >"$R/home/$me/.ssh/authorized_keys"
cat >"$run/sshd_config" <<EOF
Include $R/etc/ssh/sshd_config.d/*.conf
Port $port
ListenAddress 127.0.0.1
HostKey $run/hostkey
PidFile $run/sshd.pid
AuthorizedKeysFile $R/home/%u/.ssh/authorized_keys
StrictModes no
UsePAM no
AllowStreamLocalForwarding yes
EOF
dropin="$R/etc/ssh/sshd_config.d/05-zestssh-host.conf"
ak="$R/home/$me/.ssh/authorized_keys"
cp "$ak" "$run/ak.own"
nothing_written() {
  [ ! -e "$dropin" ] && [ ! -e "$R/etc/zestssh-host/host.json" ] && [ ! -e "$R/var/lib/zestssh-host/state" ] &&
    [ ! -e "$R/etc/zestssh-host/ca.pub" ] && [ ! -e "$R/etc/zestssh-host/principals" ] && cmp -s "$ak" "$run/ak.own"
}

# ── Not configured: nothing changes until host.conf names a way in ──
# host.conf as the package brings it (no admin key, no CA, KEYS_ONLY=1), as the package's install runs it.
cp "$host/host.conf" "$R/etc/zestssh-host/host.conf"
"$zh" configure 2>"$run/notconf.err"
rc=$?
check "host.conf as it comes: configure changes nothing and exits 3 (not configured)" "[ $rc -eq 3 ] && nothing_written"
check "and says so" \
  "grep -qF 'ZestSSH Host is installed but not configured: add admin keys or a CA to /etc/zestssh-host/host.conf, then run zestssh-host configure' '$run/notconf.err'"
check "zestssh-host status says not configured" "'$zh' status | grep -q '^not configured: ZestSSH Host is installed but not configured'"
check "the package's install takes exit 3 as not configured, not as a failure" \
  "dpkg-deb -I '$deb' postinst | grep -q '\"\$rc\" -ne 3' && rpm -qp --scripts '$rpm' 2>/dev/null | grep -q '\"\$rc\" -ne 3'"
printf 'ADMIN_ACCOUNT=%s\nKEYS_ONLY=0\n' "$me" >"$R/etc/zestssh-host/host.conf"
"$zh" configure 2>/dev/null
rc=$?
check "an account and KEYS_ONLY=0 but no key or CA: the same (exit 3, nothing written)" "[ $rc -eq 3 ] && nothing_written"

# Keys only where sshd would take none of the keys and no certificate: refused before anything is written.
keyconf() { printf 'ADMIN_ACCOUNT=%s\nADMIN_KEY=%s\nKEYS_ONLY=%s\n' "$me" "$(cat "$run/admin.pub")" "$1" >"$R/etc/zestssh-host/host.conf"; }
cp "$run/sshd_config" "$run/sshd_config.keys-elsewhere"
sed -i 's|^AuthorizedKeysFile .*|AuthorizedKeysFile /nonexistent/%u|' "$run/sshd_config.keys-elsewhere"
keyconf 1
ZESTSSH_HOST_SSHD_CONFIG="$run/sshd_config.keys-elsewhere" "$zh" configure 2>"$run/keys-elsewhere.err"
rc=$?
check "keys only, and sshd reads its keys from elsewhere: refused, said why, nothing written" \
  "[ $rc -eq 1 ] && grep -q 'keys only (KEYS_ONLY=1) refused' '$run/keys-elsewhere.err' && grep -q 'AuthorizedKeysFile' '$run/keys-elsewhere.err' && nothing_written"
cp "$run/sshd_config" "$run/sshd_config.nopubkey"
echo 'PubkeyAuthentication no' >>"$run/sshd_config.nopubkey"
ZESTSSH_HOST_SSHD_CONFIG="$run/sshd_config.nopubkey" "$zh" configure 2>/dev/null
rc=$?
check "keys only, and sshd takes no keys at all: refused, nothing written" "[ $rc -eq 1 ] && nothing_written"
printf 'CA_KEY=%s\nPRINCIPALS=ops=%s\nKEYS_ONLY=1\n' "$(cat "$run/ca.pub")" "$me" >"$R/etc/zestssh-host/host.conf"
ZESTSSH_HOST_SSHD_CONFIG="$run/sshd_config.nopubkey" "$zh" configure 2>/dev/null
rc=$?
check "keys only with the CA alone, and sshd takes no certificates: refused, nothing written" "[ $rc -eq 1 ] && nothing_written"
# KEYS_ONLY=0 with keys sshd does not read: configured (passwords stay), with a warning.
keyconf 0
ZESTSSH_HOST_SSHD_CONFIG="$run/sshd_config.keys-elsewhere" "$zh" configure 2>"$run/keys-elsewhere0.err"
rc=$?
check "KEYS_ONLY=0 with keys sshd does not read: configured, passwords left, and a warning" \
  "[ $rc -eq 0 ] && ! grep -q PasswordAuthentication '$dropin' && grep -q 'warning: sshd does not take' '$run/keys-elsewhere0.err'"
"$zh" unconfigure 2>/dev/null
check "(unconfigured again: as before)" "nothing_written"

cat >"$R/etc/zestssh-host/host.conf" <<EOF
ADMIN_ACCOUNT=$me
ADMIN_KEY=$(cat "$run/admin.pub")
CA_KEY=$(cat "$run/ca.pub")
PRINCIPALS=ops=$me
MODE=unattended
KEYS_ONLY=1
EOF

# ── configure ──
"$zh" configure 2>"$run/configure.err"
rc=$?
check "configure succeeds, and says what it set (no key in it)" \
  "[ $rc -eq 0 ] && grep -q 'configured: mode unattended, admin keys 1 for $me, CA set (1 principals), keys only 1' '$run/configure.err' && ! grep -q AAAA '$run/configure.err'"
check "zestssh-host status says configured" "'$zh' status | grep -q '^configured: host.json'"
check "sshd's drop-in: the CA, the principals' files, passwords off" \
  "grep -qx 'TrustedUserCAKeys $R/etc/zestssh-host/ca.pub' '$dropin' && grep -qx 'AuthorizedPrincipalsFile $R/etc/zestssh-host/principals/%u' '$dropin' && grep -qx 'PasswordAuthentication no' '$dropin' && grep -qx 'KbdInteractiveAuthentication no' '$dropin'"
check "the principals' file names ops for this account" "[ \"\$(cat '$R/etc/zestssh-host/principals/$me')\" = ops ]"
check "the admin key is in authorized_keys, its type and base64 and the Host's mark only" \
  "grep -qx \"\$(cut -d' ' -f1,2 '$run/admin.pub') zestssh-host\" '$R/home/$me/.ssh/authorized_keys'"
check "the account's own line is left as it was" "grep -q 'own@example.test' '$R/home/$me/.ssh/authorized_keys'"
check "authorized_keys is the account's alone (0600)" "[ \"\$(stat -c %a '$R/home/$me/.ssh/authorized_keys')\" = 600 ]"
check "host.json names the socket screen and the time limit, and nothing secret" \
  "python3 -c 'import json,sys; j=json.load(open(sys.argv[1])); assert j[\"zestsshHost\"]==1 and j[\"mode\"]==\"unattended\" and j[\"attendLimitMinutes\"]==60 and j[\"screens\"]==[{\"kind\":\"vnc\",\"socket\":\"~/.zestssh-host/vnc.sock\"}]' '$R/etc/zestssh-host/host.json'"
check "sshd -T reads the Host's settings" \
  "/usr/sbin/sshd -T -f '$run/sshd_config' -C user=$me,host=localhost,addr=127.0.0.1 2>/dev/null | grep -qx 'passwordauthentication no'"

# A setting sshd refuses leaves everything as it was.
cp "$dropin" "$run/dropin.good"
cp "$run/sshd_config" "$run/sshd_config.good"
cp "$R/etc/zestssh-host/host.conf" "$run/host.conf.before"
cp "$R/etc/zestssh-host/ca.pub" "$run/ca.pub.good"
echo "KEYS_ONLY=0" >>"$R/etc/zestssh-host/host.conf"
# (Another CA as well: the security pass, S14.)
echo "CA_KEY=$(cat "$run/stranger.pub")" >>"$R/etc/zestssh-host/host.conf"
# (And another admin key: the keys go in before sshd is asked, and the ones of before are put back.)
echo "ADMIN_KEY=$(cat "$run/teammate.pub")" >>"$R/etc/zestssh-host/host.conf"
cp "$ak" "$run/ak.good"
echo "NoSuchSetting yes" >>"$run/sshd_config"
"$zh" configure 2>"$run/refused.err"
refused=$?
cp "$run/sshd_config.good" "$run/sshd_config"
cp "$run/host.conf.before" "$R/etc/zestssh-host/host.conf"
check "configure refused by sshd exits 1" "[ $refused -eq 1 ]"
check "and puts the Host's drop-in back as it was" "cmp -s '$dropin' '$run/dropin.good'"
check "S14: and the CA key sshd trusts is the one it had" "cmp -s '$R/etc/zestssh-host/ca.pub' '$run/ca.pub.good'"
check "and the admin keys are the ones it had" "cmp -s '$ak' '$run/ak.good'"
# Configured, then host.conf names nobody: refused, the Host's settings left as they were.
printf 'ADMIN_ACCOUNT=%s\nKEYS_ONLY=1\n' "$me" >"$R/etc/zestssh-host/host.conf"
"$zh" configure 2>"$run/nobody.err"
rc=$?
cp "$run/host.conf.before" "$R/etc/zestssh-host/host.conf"
check "configured, then no key and no CA: refused, nothing changed" \
  "[ $rc -eq 1 ] && grep -q 'nothing changed' '$run/nobody.err' && cmp -s '$dropin' '$run/dropin.good' && cmp -s '$ak' '$run/ak.good'"

# The security pass, I2: the installed script (root's; a stand-in stat says so) reads no test variable, so
# ZESTSSH_HOST_ROOT does not let it skip its root check.
mkdir -p "$run/rootowned"
printf '#!/bin/sh\necho 0\n' >"$run/rootowned/stat"
chmod +x "$run/rootowned/stat"
PATH="$run/rootowned:$PATH" "$zh" configure 2>"$run/i2.err"
i2=$?
check "I2: as installed, the test root is not taken (configure wants root)" "[ $i2 -eq 1 ] && grep -q 'run it as root' '$run/i2.err'"

# Bad settings are refused before anything is written.
cp "$R/etc/zestssh-host/host.conf" "$run/host.conf.good"
for bad in 'ADMIN_KEY=command="rm -rf /" ssh-ed25519 AAAA' 'PRINCIPALS=ops' 'PRINCIPALS=o$ps=root' 'MODE=watching' 'KEYS_ONLY=yes' 'ATTEND_LIMIT=0' 'ATTEND_LIMIT=2000'; do
  cp "$run/host.conf.good" "$R/etc/zestssh-host/host.conf"
  echo "$bad" >>"$R/etc/zestssh-host/host.conf"
  "$zh" configure 2>/dev/null
  rc=$?
  check "refused: $bad" "[ $rc -eq 1 ] && cmp -s '$dropin' '$run/dropin.good'"
done
cp "$run/host.conf.good" "$R/etc/zestssh-host/host.conf"
# The security pass, S5: no KEYS_ONLY line is keys only (the package brought SSH); 0 leaves passwords.
grep -v '^KEYS_ONLY=' "$run/host.conf.good" >"$R/etc/zestssh-host/host.conf"
"$zh" configure 2>/dev/null
check "S5: with no KEYS_ONLY, passwords are off" "grep -qx 'PasswordAuthentication no' '$dropin'"
echo "KEYS_ONLY=0" >>"$R/etc/zestssh-host/host.conf"
"$zh" configure 2>/dev/null
check "S5: KEYS_ONLY=0 leaves passwords as they were" "! grep -q 'PasswordAuthentication' '$dropin'"
cp "$run/host.conf.good" "$R/etc/zestssh-host/host.conf"
"$zh" configure 2>/dev/null

# ── Signing in, through the Host's settings ──
/usr/sbin/sshd -f "$run/sshd_config" -D -E "$run/sshd.log" &
pids+=($!)
for i in $(seq 1 20); do (echo >/dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.25; done
sshopt=(-p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o LogLevel=ERROR)
check "the admin key signs in" "ssh ${sshopt[*]} -i '$run/admin' $me@127.0.0.1 true"
check "the team CA's certificate signs in for its principal (ops)" "ssh ${sshopt[*]} -i '$run/teammate' $me@127.0.0.1 true"
check "a certificate of the same CA for another principal does not" "! ssh ${sshopt[*]} -i '$run/stranger' $me@127.0.0.1 true 2>/dev/null"
offered="$(ssh -v -p $port -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes \
  -o PreferredAuthentications=none $me@127.0.0.1 true 2>&1 | tr -d '\r' | sed -n 's/.*Authentications that can continue: //p' | head -n 1)"
echo "     sshd offers: $offered"
check "sshd offers keys alone, no password (keys only)" "[ '$offered' = publickey ]"

# ── The screen: x11vnc on Xvfb, started by the Host, reached through SSH ──
if [ ! -x "$pkgs/root/usr/bin/x11vnc" ] || [ ! -x "$pkgs/root/usr/bin/Xvfb" ]; then
  (cd "$pkgs" && apt-get download x11vnc libvncserver1 libvncclient1 xvfb xserver-common libxfont2 libfontenc1 \
    x11-xkb-utils xkb-data libxkbfile1 libpixman-1-0 libxcvt0 >/dev/null 2>&1 && for f in *.deb; do dpkg-deb -x "$f" root; done)
fi
export LD_LIBRARY_PATH="$pkgs/root/usr/lib/x86_64-linux-gnu"
vhome="$run/vnc-home"
mkdir -p "$vhome"
# The security pass, I1: an ~/.x11vncrc the server must never read (here it would write a log).
printf -- '-o %s\n' "$run/x11vncrc-read.log" >"$vhome/.x11vncrc"
"$pkgs/root/usr/bin/Xvfb" :$display -screen 0 1024x768x24 -nolisten tcp -xkbdir "$pkgs/root/usr/share/X11/xkb" >"$run/xvfb.log" 2>&1 &
pids+=($!)
sleep 2
env -u WAYLAND_DISPLAY HOME="$vhome" DISPLAY=:$display PATH="$pkgs/root/usr/bin:$PATH" "$zh" vnc >"$run/vnc.log" 2>&1 &
pids+=($!)
sock="$vhome/.zestssh-host/vnc.sock"
for i in $(seq 1 40); do [ -S "$sock" ] && break; sleep 0.25; done
check "zestssh-host vnc makes its socket" "[ -S '$sock' ]"
check "in a folder only the account enters (0700)" "[ \"\$(stat -c %a '$vhome/.zestssh-host')\" = 700 ]"
check "and nothing listens on TCP for it (5900 is closed)" "! (echo >/dev/tcp/127.0.0.1/5900) 2>/dev/null"
check "I1: x11vnc did not read the account's ~/.x11vncrc" "[ ! -e '$run/x11vncrc-read.log' ]"

ssh "${sshopt[@]}" -i "$run/admin" -N -L "$run/local.sock:$sock" "$me@127.0.0.1" &
pids+=($!)
for i in $(seq 1 40); do [ -S "$run/local.sock" ] && break; sleep 0.25; done
handshake="$(python3 - "$run/local.sock" <<'PY'
import socket, struct, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(5)
s.connect(sys.argv[1])
banner = s.recv(12)
s.sendall(b'RFB 003.008\n')
n = s.recv(1)[0]
types = list(s.recv(n))
s.sendall(bytes([1]))
result = struct.unpack('>I', s.recv(4))[0]
s.sendall(bytes([1]))
w, h = struct.unpack('>HH', s.recv(4))
print(banner.decode().strip(), types, result, w, h)
PY
)"
echo "     through SSH: $handshake"
check "through SSH to the socket: the RFB banner, security None only, the 1024x768 screen" \
  "[ \"$handshake\" = 'RFB 003.008 [1] 0 1024 768' ]"

# ── wayvnc's command line (a stand-in records it) ──
mkdir -p "$run/stub"
printf '#!/bin/sh\necho "$@" >"%s/wayvnc.args"\n' "$run" >"$run/stub/wayvnc"
chmod 755 "$run/stub/wayvnc"
whome="$run/way-home"; mkdir -p "$whome"
env HOME="$whome" WAYLAND_DISPLAY=wayland-9 DISPLAY=:$display PATH="$run/stub:$PATH" "$zh" vnc 2>/dev/null
check "a Wayland session: wayvnc on the same socket" \
  "[ \"\$(cat '$run/wayvnc.args')\" = '--unix-socket $whome/.zestssh-host/vnc.sock' ]"
lhome="$run/link-home"; mkdir -p "$lhome" "$run/elsewhere"; ln -s "$run/elsewhere" "$lhome/.zestssh-host"
env HOME="$lhome" DISPLAY=:$display PATH="$run/stub:$PATH" "$zh" vnc 2>/dev/null
check "a ~/.zestssh-host that is a link is left alone" "[ $? -eq 1 ] && [ -z \"\$(ls -A '$run/elsewhere')\" ]"
env -u DISPLAY -u WAYLAND_DISPLAY HOME="$whome" "$zh" vnc 2>/dev/null
check "no display: it says so and exits" "[ $? -eq 1 ]"

# ── Attended mode (6.3): the helper holds the socket and asks first ──
# The RFB handshake through SSH, or "closed" where the connection is closed before the banner.
rfb() {
  python3 - "$1" <<'PY'
import socket, struct, sys
s = socket.socket(socket.AF_UNIX)
s.settimeout(40)
s.connect(sys.argv[1])
banner = s.recv(12)
if not banner:
    print('closed')
    sys.exit()
s.sendall(b'RFB 003.008\n')
n = s.recv(1)[0]
types = list(s.recv(n))
s.sendall(bytes([1]))
result = struct.unpack('>I', s.recv(4))[0]
s.sendall(bytes([1]))
w, h = struct.unpack('>HH', s.recv(4))
print(banner.decode().strip(), types, result, w, h)
s.settimeout(30)
# How the connection ends from here: the helper's limit, or Stop at the mark.
start = __import__('time').monotonic()
while True:
    try:
        if not s.recv(65536):
            break
    except socket.timeout:
        break
print('ended after %d s' % round(__import__('time').monotonic() - start))
PY
}
ahome="$run/attend-home"
mkdir -p "$ahome"
printf -- '-o %s\n' "$run/x11vncrc-attend-read.log" >"$ahome/.x11vncrc"
cp "$R/etc/zestssh-host/host.conf" "$run/host.conf.unattended"
printf 'MODE=attended\nATTEND_LIMIT=1\n' >>"$R/etc/zestssh-host/host.conf"
asock="$ahome/.zestssh-host/vnc.sock"
attend_pid=''
# The helper started as the desktop starts it, with stand-ins for the question, the mark and the limit.
start_attended() {
  [ -n "$attend_pid" ] && kill "$attend_pid" 2>/dev/null && wait "$attend_pid" 2>/dev/null
  rm -f "$asock"
  env -u WAYLAND_DISPLAY HOME="$ahome" USER="$me" DISPLAY=:$display PATH="$1:$pkgs/root/usr/bin:/usr/bin:/bin" \
    ZESTSSH_HOST_ATTEND="$run/deb/usr/lib/zestssh-host/zestssh-host-attend" ZESTSSH_HOST_ASK="$2" \
    ZESTSSH_HOST_MARK="$3" ZESTSSH_HOST_LIMIT_SECONDS="$4" "$zh" vnc >>"$run/attend.log" 2>&1 &
  attend_pid=$!
  pids+=($attend_pid)
  for i in $(seq 1 40); do [ -S "$asock" ] && break; sleep 0.25; done
}
through() {
  rm -f "$run/attend.local.sock"
  ssh "${sshopt[@]}" -i "$run/admin" -N -L "$run/attend.local.sock:$asock" "$me@127.0.0.1" &
  local tunnel=$!
  for i in $(seq 1 40); do [ -S "$run/attend.local.sock" ] && break; sleep 0.25; done
  rfb "$run/attend.local.sock"
  kill "$tunnel" 2>/dev/null
}
: >"$run/attend.log"
start_attended "/usr/bin" true 'sleep 300' 4
check "attended: the helper holds the socket" "[ -S '$asock' ]"
check "and no VNC server runs before anyone is let in" "! pgrep -u $me -f 'session.sock' >/dev/null"
allowed="$(through)"
echo "     allowed: $allowed"
check "allowed: the screen through SSH (security None only, 1024x768)" "printf '%s' '$allowed' | head -n 1 | grep -qx 'RFB 003.008 \[1\] 0 1024 768'"
# (The 4 s count from before the server starts, so under load the end comes sooner after ServerInit;
# with no limit it would be the client's 30.)
check "and it ends at the time limit (4 s here)" "printf '%s' '$allowed' | grep -Eq 'ended after [0-5] s'"
gone() { for i in $(seq 1 20); do pgrep -u $me -f 'session.sock' >/dev/null || return 0; sleep 0.25; done; return 1; }
check "the server is gone with it" "gone"
check "I1: the attended session's x11vnc did not read ~/.x11vncrc" "[ ! -e '$run/x11vncrc-attend-read.log' ]"
check "the question, its answer and the end are logged" \
  "grep -q 'asked to see the screen: allowed' '$run/attend.log' && grep -q 'no longer sees the screen (the time limit)' '$run/attend.log'"
start_attended "/usr/bin" false 'sleep 300' 60
denied="$(through)"
check "denied: the connection is closed before VNC says a word" "[ '$denied' = closed ]"
check "and the answer is logged" "grep -q 'asked to see the screen: denied' '$run/attend.log'"
start_attended "/usr/bin" 'sleep 300' 'sleep 300' 60
check "no answer: Deny (the question waits 30 s, then the connection is closed)" "[ \"\$(through)\" = closed ]"
start_attended "/usr/bin" true 'sleep 2' 60
stopped="$(through)"
# (The end is logged once the session's server has gone, which can take x11vnc a moment.)
gone
check "Stop at the mark ends it at once" "printf '%s' '$stopped' | grep -Eq 'ended after (0|1|2|3) s' && grep -q '(stopped at the screen)' '$run/attend.log'"
# The helper stopped while someone sees the screen (the person signs out): the server goes with it.
start_attended "/usr/bin" true 'sleep 300' 60
rm -f "$run/attend.local.sock"
ssh "${sshopt[@]}" -i "$run/admin" -N -L "$run/attend.local.sock:$asock" "$me@127.0.0.1" &
held_tunnel=$!
for i in $(seq 1 40); do [ -S "$run/attend.local.sock" ] && break; sleep 0.25; done
python3 -c 'import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.recv(12); time.sleep(30)' "$run/attend.local.sock" &
held=$!
for i in $(seq 1 40); do pgrep -u $me -f 'session.sock' >/dev/null && break; sleep 0.25; done
check "a session on: its server runs" "pgrep -u $me -f 'session.sock' >/dev/null"
kill "$attend_pid"; wait "$attend_pid" 2>/dev/null; attend_pid=''
check "the helper stopped (a sign-out): its session's server is gone too" "gone"
kill "$held" "$held_tunnel" 2>/dev/null
mkdir -p "$run/noask"
for c in python3 x11vnc sshd logger; do p="$(command -v $c || true)"; [ -n "$p" ] && ln -sf "$p" "$run/noask/$c"; done
ln -sf "$pkgs/root/usr/bin/x11vnc" "$run/noask/x11vnc"
env -u WAYLAND_DISPLAY -u ZESTSSH_HOST_ASK HOME="$ahome" USER="$me" DISPLAY=:$display PATH="$run/noask:/bin" \
  ZESTSSH_HOST_ATTEND="$run/deb/usr/lib/zestssh-host/zestssh-host-attend" "$zh" vnc >>"$run/attend.log" 2>&1 &
noask_pid=$!
pids+=($noask_pid)
[ -n "$attend_pid" ] && kill "$attend_pid" 2>/dev/null
for i in $(seq 1 40); do [ -S "$asock" ] && break; sleep 0.25; done
check "no way to ask (no zenity, no kdialog): refused, and said" "[ \"\$(through)\" = closed ] && grep -q 'no way to ask' '$run/attend.log'"
kill "$noask_pid" 2>/dev/null

# The VNC step holds ATTEND_LIMIT to configure's bound (1 to 1440): a value configure refuses, written
# in host.conf since, is 60 minutes there (it took up to 9999).
cp "$R/etc/zestssh-host/host.conf" "$run/host.conf.attended"
printf 'ATTEND_LIMIT=2000\n' >>"$R/etc/zestssh-host/host.conf"
: >"$run/limit.log"
rm -f "$asock"
env -u WAYLAND_DISPLAY -u ZESTSSH_HOST_LIMIT_SECONDS HOME="$ahome" USER="$me" DISPLAY=:97 PATH="/usr/bin:$pkgs/root/usr/bin:/bin" \
  ZESTSSH_HOST_ATTEND="$run/deb/usr/lib/zestssh-host/zestssh-host-attend" ZESTSSH_HOST_ASK=false ZESTSSH_HOST_MARK='sleep 300' \
  "$zh" vnc >>"$run/limit.log" 2>&1 &
limit_pid=$!
pids+=($limit_pid)
for i in $(seq 1 40); do [ -S "$asock" ] && break; sleep 0.25; done
check "ATTEND_LIMIT=2000, which configure refuses: the VNC step takes 60 minutes" "grep -q '(limit 60 minutes)' '$run/limit.log'"
kill "$limit_pid" 2>/dev/null; wait "$limit_pid" 2>/dev/null
cp "$run/host.conf.attended" "$R/etc/zestssh-host/host.conf"

# The security pass, S8. A desktop's own zenity (a stand-in that notes how it is called and says Deny):
# Deny is its default button.
mkdir -p "$run/fakezenity"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 1\n' "$run/zenity.calls" >"$run/fakezenity/zenity"
chmod +x "$run/fakezenity/zenity"
: >"$run/zenity.calls"
env -u WAYLAND_DISPLAY -u ZESTSSH_HOST_ASK HOME="$ahome" USER="$me" DISPLAY=:$display PATH="$run/fakezenity:$run/noask:/bin" \
  ZESTSSH_HOST_ATTEND="$run/deb/usr/lib/zestssh-host/zestssh-host-attend" "$zh" vnc >>"$run/attend.log" 2>&1 &
zen_pid=$!
pids+=($zen_pid)
rm -f "$asock"
for i in $(seq 1 40); do [ -S "$asock" ] && break; sleep 0.25; done
check "S8: zenity asks with Deny as its default button" "[ \"\$(through)\" = closed ] && grep -q -- '--question --default-cancel' '$run/zenity.calls'"
# A Deny pauses the questions: what comes in the next 30 seconds is closed unasked.
check "S8: a connection right after a Deny is closed without a question" \
  "[ \"\$(through)\" = closed ] && [ \"\$(grep -c -- '--question' '$run/zenity.calls')\" = 1 ] && grep -q 'closed without asking' '$run/attend.log'"
kill "$zen_pid" 2>/dev/null
# kdialog alone could ask but show no mark: refused.
mkdir -p "$run/kdonly"
printf '#!/bin/sh\nexit 0\n' >"$run/kdonly/kdialog"
chmod +x "$run/kdonly/kdialog"
env -u WAYLAND_DISPLAY -u ZESTSSH_HOST_ASK HOME="$ahome" USER="$me" DISPLAY=:$display PATH="$run/kdonly:$run/noask:/bin" \
  ZESTSSH_HOST_ATTEND="$run/deb/usr/lib/zestssh-host/zestssh-host-attend" "$zh" vnc >>"$run/attend.log" 2>&1 &
kd_pid=$!
pids+=($kd_pid)
rm -f "$asock"
for i in $(seq 1 40); do [ -S "$asock" ] && break; sleep 0.25; done
check "S8: kdialog alone (no mark could show): refused" "[ \"\$(through)\" = closed ]"
kill "$kd_pid" 2>/dev/null
# The installed helper is root's: it reads no stand-in (as if root owned this copy).
cat >"$run/s8_installed.py" <<'PY'
import importlib.machinery, importlib.util, os, sys
path = sys.argv[1]
def load(owner):
    real = os.stat
    os.stat = lambda p, *a, **k: type('S', (), {'st_uid': owner})() if os.path.basename(p) == 'zestssh-host-attend' else real(p, *a, **k)
    try:
        loader = importlib.machinery.SourceFileLoader('attend%d' % owner, path)
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        return m
    finally:
        os.stat = real
assert load(0).stand_in('ZESTSSH_HOST_ASK') is None
assert load(os.getuid()).stand_in('ZESTSSH_HOST_ASK') == 'true'
PY
check "S8: the installed helper reads no stand-in; a copy of the account's own does" \
  "ZESTSSH_HOST_ASK=true python3 '$run/s8_installed.py' '$run/deb/usr/lib/zestssh-host/zestssh-host-attend' 2>/dev/null"
cp "$run/host.conf.unattended" "$R/etc/zestssh-host/host.conf"

# ── unconfigure ──
"$zh" unconfigure 2>/dev/null
check "unconfigure takes the drop-in, the CA, the principals and host.json away" \
  "[ ! -e '$dropin' ] && [ ! -e '$R/etc/zestssh-host/ca.pub' ] && [ ! -e '$R/etc/zestssh-host/principals' ] && [ ! -e '$R/etc/zestssh-host/host.json' ]"
check "and the admin key, leaving the account's own line" \
  "! grep -q 'zestssh-host\$' '$R/home/$me/.ssh/authorized_keys' && grep -q 'own@example.test' '$R/home/$me/.ssh/authorized_keys'"
check "and leaves host.conf, the admin's" "[ -f '$R/etc/zestssh-host/host.conf' ]"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
