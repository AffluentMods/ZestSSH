#!/bin/sh
# Adds ZestSSH to this user's applications and makes it the app that opens
# zestssh:// links (a host someone shared, a link from the website), from
# wherever this folder was unpacked. It can open ssh:// links too (a host
# named on a wiki or a web page, typed into Quick connect): it is made the
# app for those only where no app is set for them yet. Run it once after
# unpacking, and again after moving the folder. It writes one file for this
# user only (~/.local/share/applications/com.affluentlabs.zestssh.desktop)
# and needs no root. To undo it, delete that file.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
if [ ! -x "$here/zestssh" ]; then
  echo "zestssh is not next to this script ($here): run it from the unpacked ZestSSH folder." >&2
  exit 1
fi

apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
entry="$apps/com.affluentlabs.zestssh.desktop"
mkdir -p "$apps"

# Exec ends in %u: a link opened is handed to zestssh, which gives it to the
# ZestSSH already running (one per session) or starts with it.
cat > "$entry" <<EOF
[Desktop Entry]
Type=Application
Name=ZestSSH
Comment=The Fresh SSH Client
Exec="$here/zestssh" %u
Icon=$here/data/flutter_assets/assets/ZestSSH.png
Terminal=false
Categories=Network;RemoteAccess;
MimeType=x-scheme-handler/zestssh;x-scheme-handler/ssh;
StartupWMClass=com.affluentlabs.zestssh
EOF

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$apps" >/dev/null 2>&1 || true
fi
if command -v xdg-mime >/dev/null 2>&1; then
  xdg-mime default com.affluentlabs.zestssh.desktop x-scheme-handler/zestssh
  # ssh:// links: never taken from an app already set for them.
  if [ -z "$(xdg-mime query default x-scheme-handler/ssh 2>/dev/null || true)" ]; then
    xdg-mime default com.affluentlabs.zestssh.desktop x-scheme-handler/ssh
    echo "ZestSSH opens ssh:// links too: no other app was set for them."
  fi
  echo "ZestSSH is in your applications and opens zestssh:// links ($entry)."
else
  echo "ZestSSH is in your applications ($entry). xdg-mime was not found, so zestssh:// links may not open it until your desktop reads the entry again."
fi
