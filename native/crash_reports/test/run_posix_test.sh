#!/usr/bin/env bash
# Crash reports on Linux (native/crash_reports): builds the test program with
# the handler, crashes it each way, and checks the report it leaves: the
# format, the right signal, frames that addr2line turns into the function that
# crashed, nothing of the machine's paths, the newest 10 kept, the older
# folder name followed. In WSL, from Windows:
#   wsl -d Ubuntu -- bash /mnt/c/.../native/crash_reports/test/run_posix_test.sh [copy-a-sample-to-dir]
set -u
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d /tmp/zest-crash-test.XXXXXX)"
sample_dir="${1:-}"
pass=0
fail=0
ok() { pass=$((pass + 1)); echo "PASS $*"; }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }

cc -std=c11 -Wall -Wextra -Werror -O1 -g -DZEST_CRASH_TEST_TRIGGER \
  -o "$work/zest_crash_test" "$here/crash_test_main.c" "$here/../zest_crash_posix.c" -lpthread \
  || { echo "FAIL: the test program did not build"; exit 1; }
ok "builds with -Wall -Wextra -Werror"

# A crash the way <how> asks; the report it leaves is checked.
check_crash() {
  local how="$1" signal_name="$2" signal_number="$3" want_function="$4"
  local home="$work/home-$how"
  mkdir -p "$home"
  ( cd "$work" && env -i HOME="$home" PATH=/usr/bin:/bin ./zest_crash_test "--zest-crash-test=$how" ) \
    >/dev/null 2>&1
  local status=$?
  local folder="$home/.local/share/com.affluentlabs.zestssh/crash-reports"
  local reports=("$folder"/report-*.txt)
  if [ "$status" -eq $((128 + signal_number)) ]; then ok "$how: ended by $signal_name as before"; else bad "$how: exit $status, not $((128 + signal_number))"; fi
  if [ ${#reports[@]} -eq 1 ] && [ -f "${reports[0]}" ]; then ok "$how: one report"; else bad "$how: no report in $folder"; return; fi
  local report="${reports[0]}"
  local name; name="$(basename "$report")"
  [[ "$name" =~ ^report-[0-9]{8}T[0-9]{6}Z\.txt$ ]] && ok "$how: file name $name" || bad "$how: file name $name"
  [ -f "${report%.txt}.new" ] && ok "$how: .new marker" || bad "$how: no .new marker"
  [ "$(head -n 1 "$report")" = "ZestSSH crash report 1" ] && ok "$how: first line" || bad "$how: first line"
  [ "$(tail -n 1 "$report")" = "end" ] && ok "$how: complete" || bad "$how: no end line"
  grep -qx "app: 9.8.7+654" "$report" && grep -qx "source: linux-runner" "$report" && grep -qx "arch: x86_64" "$report" \
    && ok "$how: app, source, arch" || bad "$how: app, source or arch"
  grep -qx "kind: $signal_name" "$report" && grep -q "^code: $signal_number/" "$report" \
    && ok "$how: kind $signal_name" || bad "$how: kind"
  grep -Eq '^os: Linux [^ ]+' "$report" && ok "$how: os" || bad "$how: os"
  grep -Eq '^uptime-ms: [0-9]+$' "$report" && grep -Eq '^thread: [0-9]+$' "$report" && grep -Eq '^time: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$report" \
    && ok "$how: time, uptime, thread" || bad "$how: time, uptime or thread"
  grep -Eq '^  zest_crash_test build-id=[0-9a-f]{40}$' "$report" && ok "$how: module build id" || bad "$how: module build id"
  # Nothing of the machine: no folder (the program ran from $work, its home
  # was $home), no environment.
  if grep -q -e "$work" -e "$home" -e "/tmp/" -e "/home/" -e "PATH=" "$report"; then bad "$how: a path or the environment in the report"; else ok "$how: no path, no environment"; fi
  # The frames' offsets are the program's: addr2line names the function.
  local offsets; offsets="$(grep -E '^  [0-9]+ zest_crash_test\+0x' "$report" | sed -E 's/.*\+(0x[0-9a-f]+)/\1/')"
  local functions; functions="$(for o in $offsets; do addr2line -f -e "$work/zest_crash_test" "$o" | head -n 1; done)"
  if echo "$functions" | grep -q "$want_function"; then ok "$how: addr2line finds $want_function"; else bad "$how: addr2line found: $(echo $functions)"; fi
  if [ -n "$sample_dir" ] && [ "$how" = "segv" ]; then mkdir -p "$sample_dir" && cp "$report" "$sample_dir/linux-sigsegv.txt"; fi
}

check_crash segv SIGSEGV 11 zest_crash_test_if_asked
check_crash thread-segv SIGSEGV 11 crash_on_thread
check_crash abort SIGABRT 6 zest_crash_test_if_asked
check_crash illegal SIGILL 4 zest_crash_test_if_asked
check_crash fpe SIGFPE 8 zest_crash_test_if_asked

# The newest 10 are kept, with their companions; the others go at start.
home="$work/home-keep"
folder="$home/.local/share/com.affluentlabs.zestssh/crash-reports"
mkdir -p "$folder"
for i in $(seq 10 21); do
  touch "$folder/report-202611${i}T120000Z.txt" "$folder/report-202611${i}T120000Z.new"
done
touch "$folder/keep-dumps"
( cd "$work" && env -i HOME="$home" PATH=/usr/bin:/bin ./zest_crash_test ) >/dev/null 2>&1
left=$(ls "$folder"/report-*.txt | wc -l)
if [ "$left" -eq 10 ] && [ ! -e "$folder/report-20261110T120000Z.txt" ] && [ ! -e "$folder/report-20261111T120000Z.new" ] \
  && [ -e "$folder/report-20261121T120000Z.txt" ] && [ -e "$folder/keep-dumps" ]; then
  ok "the newest 10 kept, the two oldest gone with their markers"
else
  bad "keep newest: $left left"
fi

# XDG_DATA_HOME is followed; where only the older folder (zestssh) is there,
# path_provider_linux uses it, and so does the handler.
xdg="$work/xdg"
mkdir -p "$xdg/zestssh"
( cd "$work" && env -i HOME="$work/nohome" XDG_DATA_HOME="$xdg" PATH=/usr/bin:/bin ./zest_crash_test --zest-crash-test=segv ) >/dev/null 2>&1
ls "$xdg/zestssh/crash-reports"/report-*.txt >/dev/null 2>&1 && ok "XDG_DATA_HOME and the older folder" || bad "XDG_DATA_HOME or the older folder"

echo "passed $pass, failed $fail"
rm -rf "$work"
[ "$fail" -eq 0 ]
