#!/usr/bin/env bash
# Fuzz targets for the ZestSSH Host's RDP server (version B, the spike), as the app's native ones run
# (packages/zest_native/rust/fuzz/run.sh): libFuzzer built from source by libfuzzer-sys, on the pinned
# stable toolchain (../rust-toolchain.toml), coverage from rustc's sanitizer coverage pass. What a run
# finds is a panic, an allocation over the harness's cap, a hang (-timeout) or memory past -rss_limit_mb.
#
#   fuzz/run.sh build                 build every target
#   fuzz/run.sh seeds                 write the seed corpora: a client's opening X.224 Connection Request;
#                                     a helper's Hello, a part and Idle; a key and a move; the question's messages
#   fuzz/run.sh run <target> [secs]   fuzz one target (default 300 s); corpus/<target>/ grows, a crash
#                                     lands in artifacts/<target>/
#   fuzz/run.sh repro <target> <file> run one input again, with its panic
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here"
host="$(rustc -vV | sed -n 's/^host: //p')"
flags=(
  -Cpasses=sancov-module
  -Cllvm-args=-sanitizer-coverage-level=4
  -Cllvm-args=-sanitizer-coverage-inline-8bit-counters
  -Cllvm-args=-sanitizer-coverage-pc-table
  -Cllvm-args=-sanitizer-coverage-trace-compares
  --cfg fuzzing
  -Cdebug-assertions
  -Coverflow-checks
)
case "$host" in
  *windows-msvc) flags+=(-Clink-arg=/include:main -Clink-arg=/OPT:NOREF) ;;
esac
export RUSTFLAGS="${flags[*]}"
bin="$here/target/$host/release"
exe=""
case "$host" in *windows*) exe=".exe" ;; esac
case "${1:-}" in
  build)
    cargo build --release --target "$host" --bins
    ;;
  seeds)
    # TPKT, X.224 Connection Request, RDP_NEG_REQ for standard RDP security (what the spike takes).
    mkdir -p corpus/server_connection
    printf '\x03\x00\x00\x13\x0e\xe0\x00\x00\x00\x00\x00\x01\x00\x08\x00\x00\x00\x00\x00' \
      > corpus/server_connection/x224_connection_request
    # The split's link: a helper's Hello (version 1, 64 by 48), one part of one pixel, Idle; and the
    # service's input (a key down, a move).
    mkdir -p corpus/helper_link
    printf '\x01\x06\x00\x00\x00\x01\x00\x40\x00\x30\x00\x02\x0e\x00\x00\x00\x01\x00\x00\x00\x00\x00\x01\x00\x01\x00\x10\x20\x30\xff\x03\x00\x00\x00\x00' \
      > corpus/helper_link/hello_part_idle
    printf '\x10\x04\x00\x00\x00\x1d\x00\x00\x01\x12\x04\x00\x00\x00\x0a\x00\x14\x00' \
      > corpus/helper_link/key_and_move
    # The attended question's link: two questions (60 s each), and a Yes and a No.
    printf '\x20\x01\x00\x00\x00\x3c\x00\x20\x02\x00\x00\x00\x3c\x00' \
      > corpus/helper_link/two_questions
    printf '\x21\x01\x00\x00\x00\x01\x21\x02\x00\x00\x00\x00' \
      > corpus/helper_link/yes_and_no
    ;;
  run)
    t="${2:?target}"
    secs="${3:-300}"
    shift 3 || shift $#
    mkdir -p "corpus/$t" "artifacts/$t"
    cargo build --release --target "$host" --bin "$t"
    "$bin/$t$exe" "corpus/$t" \
      -max_total_time="$secs" -timeout=20 -rss_limit_mb=4096 -max_len=65536 \
      -artifact_prefix="artifacts/$t/" -print_final_stats=1 "$@"
    ;;
  repro)
    "$bin/${2:?target}$exe" "${3:?input}"
    ;;
  *)
    sed -n '2,11p' "$0"
    exit 2
    ;;
esac
