#!/usr/bin/env bash
# evidence: With BSD stat (macOS) a merge log rewritten in place with the same size inside one second is read again, so the ticket status reports the new pull request and not the cached one.
# verify: fix
# mutate: scripts/lib/ticket-status.sh::stat -f '%z:%Fm:%i'
# not-shown: The macOS-only home lookup in the worker readiness check and the test-suite changes (https://man.freebsd.org/cgi/man.cgi?query=stat&sektion=1)
set -o pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

command -v jq >/dev/null 2>&1 || setup_error jq
# shellcheck disable=SC1091
. scripts/lib/ticket-status.sh || setup_error "cannot source ticket-status.sh"

stat() {
    case "$1" in
        -c) return 1 ;;
        -f) python3 -I -c 'import os,sys
s = os.stat(sys.argv[2])
print(s.st_size, s.st_mtime_ns if "%Fm" in sys.argv[1] else s.st_mtime_ns // 10**9, s.st_ino, sep=":")' "$2" "$3" ;;
    esac
}
ts_merge_rows() { cat -- "$log"; }

base="$(mktemp -d "${TMPDIR:-$HOME}/ev12715.XXXXXX")" || setup_error tmpdir # prim-ok: private fixture dir
trap 'rm -rf -- "$base"' EXIT
log="$base/status-events.jsonl"

row() { printf '{"event":"merge","key":"ACME-1","contract":"no","pr":"%s"}\n' "$1" > "$log"; python3 -I -c 'import os,sys; t = 1700000000 * 10**9 + int(sys.argv[2]); os.utime(sys.argv[1], ns=(t, t))' "$log" "$2" || setup_error utime; }

row 11 100000000
_ts_merge_last "$log" ACME-1 || fail "the first read found no merge row"
echo "first read: pull request $TS_ML_PR"
[ "$TS_ML_PR" = 11 ] || fail "the first read did not return pull request 11"
row 12 900000000
_ts_merge_last "$log" ACME-1 || fail "the second read found no merge row"
echo "after a same-size rewrite in the same second: pull request $TS_ML_PR"
[ "$TS_ML_PR" = 12 ] || fail "the second read returned the cached pull request"

echo "EVIDENCE-CLAIM holds"
