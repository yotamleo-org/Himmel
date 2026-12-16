#!/usr/bin/env bash
# evidence: With no GNU timeout or gtimeout on PATH (a stock Mac, whose BSD /usr/bin/timeout has no --version), timeout-bin.sh still resolves a bound: a hung sleep 30 is killed inside its 1s bound with rc 124, fast commands return their own rc 0 and 7 at once, and -k escalates to KILL for a child that traps TERM.
# not-shown: a real stock macOS 12-15 host and the callers' own flows (review-round, grant-round), which the per-caller suites cover; the PATH here is a stub dir holding only the tools the watchdog needs
# mutate: scripts/lib/timeout-bin.sh:51
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lib/timeout-bin.sh ] || { echo "setup: timeout-bin.sh absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-11744.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private stub PATH
trap 'rm -rf "$w"' EXIT
lib="$PWD/scripts/lib/timeout-bin.sh"
bin="$w/bin"; mkdir -p "$bin"
for t in env bash sh sleep mktemp rm cat pkill perl; do
    p=$(command -v "$t") || { echo "setup: $t absent"; exit 2; }
    ln -s "$p" "$bin/$t"
done
printf '#!/bin/sh\nexit 1\n' > "$bin/timeout"; chmod +x "$bin/timeout"

run() {
    local t0=$SECONDS rc=0
    PATH="$bin" bash -c '. "$1"; shift; if [ -z "$_TIMEOUT_BIN" ]; then exit 99; fi; "$_TIMEOUT_BIN" "$@"' _ "$lib" "$@" >/dev/null 2>&1 || rc=$?
    echo "rc=$rc secs=$((SECONDS - t0))"
}

echo "== stub PATH has no GNU timeout/gtimeout"
r1=$(run 1 sleep 30.444); echo "  hung sleep 30 under 1s:     $r1"
r2=$(run 5 sh -c 'exit 0'); echo "  fast exit 0:                $r2"
r3=$(run 5 sh -c 'exit 7'); echo "  fast exit 7:                $r3"
r4=$(run -k 1 1 sh -c 'trap "" TERM; sleep 30.555'); echo "  -k 1 1 TERM-trapping child: $r4"
sleep 1
leak=$(pgrep -f 'sleep 30\.[45]{3}' 2>/dev/null | wc -l | tr -d ' ')
echo "  leaked sleepers:            $leak"
pkill -f 'sleep 30\.[45]{3}' 2>/dev/null || true

case "$r1" in "rc=124 secs="[0-4]) ;; *) fail "hung command not bounded with rc 124 ($r1)" ;; esac
case "$r2" in "rc=0 secs="[01]) ;; *) fail "fast exit 0 not passed through ($r2)" ;; esac
case "$r3" in "rc=7 secs="[01]) ;; *) fail "fast exit 7 not passed through ($r3)" ;; esac
case "$r4" in "rc=137 secs="[0-5]) ;; *) fail "-k did not escalate to KILL ($r4)" ;; esac
[ "$leak" = 0 ] || fail "$leak sleeper(s) outlived the bound"
echo "EVIDENCE-CLAIM holds"
