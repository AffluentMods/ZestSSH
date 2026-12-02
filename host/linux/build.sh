#!/bin/bash
# Builds the ZestSSH Host's Linux packages into host/linux/out: zestssh-host_<version>_all.deb and
# zestssh-host-<version>-1.noarch.rpm. Needs dpkg-deb and rpmbuild, as an ordinary user (no root).
# Unsigned: the repository's signing key signs them where they are published, as it signs the app's.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
ver="$(sed -n "s/^VERSION='\(.*\)'\$/\1/p" "$here/zestssh-host")"
[ -n "$ver" ] || { echo "no VERSION in zestssh-host" >&2; exit 1; }
out="${1:-$here/out}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

# The files, as they go on the computer.
stage() {
  install -Dm755 "$here/zestssh-host" "$1/usr/bin/zestssh-host"
  install -Dm755 "$here/zestssh-host-attend" "$1/usr/lib/zestssh-host/zestssh-host-attend"
  install -Dm644 "$here/host.conf" "$1/etc/zestssh-host/host.conf"
  install -Dm644 "$here/zestssh-host-vnc.desktop" "$1/etc/xdg/autostart/zestssh-host-vnc.desktop"
  install -Dm644 "$here/copyright" "$1/usr/share/doc/zestssh-host/copyright"
}

# ── .deb ──
deb="$work/deb"
stage "$deb"
mkdir -p "$deb/DEBIAN"
cat >"$deb/DEBIAN/control" <<EOF
Package: zestssh-host
Version: $ver
Architecture: all
Maintainer: Affluent Labs LLC <support@zestssh.com>
Depends: openssh-server, bash, util-linux, python3, x11vnc | wayvnc
Recommends: zenity | kdialog
Section: net
Priority: optional
Homepage: https://zestssh.com
Description: Opens this computer's screen to ZestSSH, through SSH only
 The ZestSSH Host lets ZestSSH open this computer's screen through SSH: the
 VNC server runs as the account whose screen it is, on a Unix socket only
 that account can reach, and nothing but sshd listens on the network.
EOF
printf '/etc/zestssh-host/host.conf\n/etc/xdg/autostart/zestssh-host-vnc.desktop\n' >"$deb/DEBIAN/conffiles"
# configure changes nothing (exit 3, and says so) until host.conf names an admin key or a CA, and never
# turns SSH passwords off without a working one: installing never shuts out an admin who signs in with a
# password. Any other failure is said, and the package stays installed.
cat >"$deb/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  rc=0
  /usr/bin/zestssh-host configure || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 3 ]; then
    echo "zestssh-host: configure did not finish (said above): fix /etc/zestssh-host/host.conf, then run: sudo zestssh-host configure" >&2
  fi
fi
EOF
cat >"$deb/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ]; then /usr/bin/zestssh-host unconfigure || true; fi
EOF
cat >"$deb/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = purge ]; then rm -rf /var/lib/zestssh-host /etc/zestssh-host; fi
EOF
chmod 755 "$deb/DEBIAN/postinst" "$deb/DEBIAN/prerm" "$deb/DEBIAN/postrm"
dpkg-deb --root-owner-group --build "$deb" "$out/zestssh-host_${ver}_all.deb" >/dev/null

# ── .rpm ──
rpmroot="$work/rpm"
mkdir -p "$rpmroot/SPECS" "$rpmroot/stage"
stage "$rpmroot/stage"
cat >"$rpmroot/SPECS/zestssh-host.spec" <<EOF
Name: zestssh-host
Version: $ver
Release: 1
Summary: Opens this computer's screen to ZestSSH, through SSH only
License: GPL-3.0-only
URL: https://zestssh.com
Vendor: Affluent Labs LLC
Packager: Affluent Labs LLC <support@zestssh.com>
BuildArch: noarch
Requires: openssh-server, bash, util-linux, python3, (x11vnc or wayvnc)
Recommends: (zenity or kdialog)

%description
The ZestSSH Host lets ZestSSH open this computer's screen through SSH: the VNC server runs as the
account whose screen it is, on a Unix socket only that account can reach, and nothing but sshd
listens on the network.

%install
cp -a $rpmroot/stage/. %{buildroot}/

%files
%attr(0755,root,root) /usr/bin/zestssh-host
%dir /usr/lib/zestssh-host
%attr(0755,root,root) /usr/lib/zestssh-host/zestssh-host-attend
%dir /etc/zestssh-host
%config(noreplace) %attr(0644,root,root) /etc/zestssh-host/host.conf
%config(noreplace) %attr(0644,root,root) /etc/xdg/autostart/zestssh-host-vnc.desktop
%doc /usr/share/doc/zestssh-host/copyright

%post
rc=0
/usr/bin/zestssh-host configure || rc=\$?
if [ "\$rc" -ne 0 ] && [ "\$rc" -ne 3 ]; then
  echo "zestssh-host: configure did not finish (said above): fix /etc/zestssh-host/host.conf, then run: sudo zestssh-host configure" >&2
fi
exit 0

%preun
if [ \$1 -eq 0 ]; then /usr/bin/zestssh-host unconfigure || :; fi

%postun
if [ \$1 -eq 0 ]; then rm -rf /var/lib/zestssh-host; fi
EOF
rpmbuild --quiet --define "_topdir $rpmroot" -bb "$rpmroot/SPECS/zestssh-host.spec" >/dev/null
cp "$rpmroot"/RPMS/noarch/zestssh-host-"$ver"-1.noarch.rpm "$out/"
echo "$out/zestssh-host_${ver}_all.deb"
echo "$out/zestssh-host-${ver}-1.noarch.rpm"
