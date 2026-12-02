#!/usr/bin/env bash
# A VNC server whose desktop says which bytes its keys typed, for checking the
# app's keys against real servers (test/native/vnc_keys_real_test.dart,
# integration_test/screen_keys_run_test.dart). For WSL (Ubuntu) or Linux, AS
# ROOT. From Windows (PowerShell; an empty argument is dropped there, so give
# x11vnc at least one option):
#
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh install
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh x11vnc "-nopw -nolookup" us
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh xvnc us
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh typed
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh clear
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh log
#   wsl -d Ubuntu -u root -e bash tool/vnc_keys_lab.sh stop
#
# x11vnc: Xvfb :20 with the XKB layout given (us, gb, de, "us,ru"...), openbox,
# an xterm in front, and x11vnc on TCP 5920 (all addresses, no password: WSL's
# NAT network is reached from this PC only) with the options given. With
# X11VNC_REL=noble or jammy in the environment, the x11vnc and libvncserver
# that Ubuntu 24.04 or 22.04 ship, unpacked under /opt by `install-releases`
# (nothing installed from them). xvnc: TigerVNC's Xvnc :21 on TCP 5920
# instead, SecurityTypes None.
#
# The xterm runs a reader that writes every byte it gets, in hex, to
# /tmp/vnc_keys_lab/typed.txt (Ctrl+C included: the terminal is raw and
# signals are off); `typed` prints it, `clear` empties it. `log` adds the raw
# key presses and releases the X server saw (xinput), for x11vnc.
#
# x11vnc looks up the name of each new client's address before it handles
# anything of that client: where the address has no name and no DNS server
# answers (WSL's own address), it handles nothing for about 10 seconds, keys
# included. -nolookup leaves that out; through SSH the client is 127.0.0.1,
# which has a name.
set -u
unset WAYLAND_DISPLAY XDG_SESSION_TYPE XDG_RUNTIME_DIR
DIR=/tmp/vnc_keys_lab
READER=/usr/local/lib/vnc_keys_lab_reader.sh

reader() {
  cat > $READER <<'EOF'
#!/bin/bash
trap '' INT QUIT TSTP
stty raw -echo -isig
exec perl -e 'open(my $o, ">>", $ARGV[0]) or die; select($o); $| = 1; while (sysread(STDIN, my $c, 1)) { printf "%02x ", ord $c }' "$1"
EOF
  chmod 755 $READER
}

desktop() { # display, layout
  export DISPLAY=$1
  setxkbmap -layout "$2" >>$DIR/server.log 2>&1
  setsid nohup openbox >$DIR/openbox.log 2>&1 &
  sleep 0.5
  setsid nohup xterm -geometry 100x30+0+0 -e $READER $DIR/typed.txt >/dev/null 2>&1 &
  sleep 1
  xdotool search --class xterm windowactivate --sync >/dev/null 2>&1 || true
}

stop() {
  pkill -f "x11vnc .*-rfbport 5920"; pkill -f "Xvfb :20"; pkill -f "Xvnc :21"
  pkill -f "xinput test-xi2"; pkill -f vnc_keys_lab_reader; sleep 0.5
}

case "${1:-}" in
  install)
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q x11vnc xvfb tigervnc-standalone-server \
      openbox xterm xdotool xinput x11-xkb-utils perl >/dev/null
    reader
    echo installed
    ;;
  install-releases)
    for rel in noble jammy; do
      cat > /etc/apt/sources.list.d/zs-$rel.sources <<EOF
Types: deb
URIs: http://archive.ubuntu.com/ubuntu/
Suites: $rel $rel-updates
Components: main universe
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
    done
    apt-get update -q >/dev/null 2>&1
    for rel in noble jammy; do
      d=/opt/x11vnc-$rel
      rm -rf $d; mkdir -p $d/debs
      for p in x11vnc libvncserver1; do
        v=$(apt-cache madison $p | awk -v r="$rel" '$0 ~ r {print $3; exit}')
        (cd $d/debs && apt-get download -q "$p=$v" >/dev/null 2>&1) && echo "$rel: $p $v"
      done
      for f in $d/debs/*.deb; do dpkg -x "$f" $d/root; done
    done
    rm -f /etc/apt/sources.list.d/zs-noble.sources /etc/apt/sources.list.d/zs-jammy.sources
    apt-get update -q >/dev/null 2>&1
    ;;
  x11vnc)
    stop >/dev/null 2>&1
    [ -x $READER ] || reader
    mkdir -p $DIR; rm -f $DIR/*
    setsid nohup Xvfb :20 -screen 0 1280x800x24 >$DIR/server.log 2>&1 &
    sleep 1
    desktop :20 "${3:-us}"
    setsid nohup xinput test-xi2 --root > $DIR/xi2.txt 2>&1 &
    if [ -n "${X11VNC_REL:-}" ]; then
      R=/opt/x11vnc-$X11VNC_REL/root
      LD_LIBRARY_PATH=$R/usr/lib/x86_64-linux-gnu $R/usr/bin/x11vnc -display :20 -rfbport 5920 -forever -shared \
        -listen 0.0.0.0 ${2:-} -o $DIR/x11vnc.log -bg >/dev/null 2>&1
    else
      x11vnc -display :20 -rfbport 5920 -forever -shared -listen 0.0.0.0 ${2:-} -o $DIR/x11vnc.log -bg >/dev/null 2>&1
    fi
    sleep 1
    grep -m1 -o 'x11vnc version: [^ ]*' $DIR/x11vnc.log
    ;;
  xvnc)
    stop >/dev/null 2>&1
    [ -x $READER ] || reader
    mkdir -p $DIR; rm -f $DIR/*
    setsid nohup Xvnc :21 -geometry 1280x800 -depth 24 -rfbport 5920 -SecurityTypes None -AlwaysShared \
      >$DIR/server.log 2>&1 &
    sleep 1.5
    desktop :21 "${2:-us}"
    echo "Xvnc :21"
    ;;
  typed)
    cat $DIR/typed.txt
    ;;
  clear)
    : > $DIR/typed.txt
    [ -e $DIR/xi2.txt ] && : > $DIR/xi2.txt
    ;;
  log)
    echo "typed: $(cat $DIR/typed.txt)"
    echo -n "X key presses (+) and releases (-), by keycode: "
    awk '/EVENT type 13 \(RawKeyPress\)/{t="+"} /EVENT type 14 \(RawKeyRelease\)/{t="-"}
         /detail:/{ if (t!="") {printf "%s%s ", t, $2; t=""} }' $DIR/xi2.txt
    echo
    ;;
  stop)
    stop
    ;;
  *)
    echo "usage: $0 install | install-releases | x11vnc \"<options>\" [layout] | xvnc [layout] | typed | clear | log | stop"
    exit 2
    ;;
esac
