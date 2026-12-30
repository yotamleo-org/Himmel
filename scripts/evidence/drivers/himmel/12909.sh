#!/usr/bin/env bash
# evidence: a SIGKILLed run of the Antigravity adapter e2e suite leaves its fixture folder, the next run sweeps it and keeps unrelated folders, and a TERM-killed run leaves none
# verify: fix
# mutate: scripts/hooks/lib-fixture-cleanup.sh::if [ -n "$empty" ]; then rmdir "$d"; else rm -rf -- "$d"; fi
set -u
# not-shown: macOS, SIGKILL itself (https://man7.org/linux/man-pages/man7/signal.7.html cannot be caught, so only the next run's sweep is shown) and a sweep skipping a folder a live suite holds (test-fixture-cleanup.sh covers it)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
[ -f scripts/hooks/test-antigravity-adapter-e2e.sh ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
command -v perl >/dev/null 2>&1 || fail "perl is missing"
tree="$PWD"
base="$(mktemp -d "$HOME/ev12909.XXXXXX")" || fail "no scratch directory" # prim-ok: the suite's folder must sit outside every temp path, so the scratch home sits in the sandbox's disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
h="$base/h"
fx="$(sed -n 's/^fixture_make_dir [^ ]* \([^ ]*\) .*/\1/p' scripts/hooks/test-antigravity-adapter-e2e.sh)"
[ -n "$fx" ] || fail "the suite names no fixture folder"
ot="${fx%-adapter-e2e}-other"
mkdir -p "$h" || fail "scratch home"

there() { if [ -e "$1" ]; then echo present; else echo gone; fi; }
new_folder() {
    local d known
    for d in "$h/$fx"-*; do
        [ -d "$d" ] || continue
        for known in "$@"; do [ "$d" = "$known" ] && continue 2; done
        printf '%s\n' "$d"
        return 0
    done
    return 1
}
start_suite() {
    HOME="$h" perl -e '$SIG{INT} = "DEFAULT"; setpgrp(0, 0); exec @ARGV' bash "$tree/scripts/hooks/test-antigravity-adapter-e2e.sh" >/dev/null 2>&1 &
    pid=$!
}
wait_for_exit() {
    local _
    for _ in $(seq 1 600); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    kill -0 "$pid" 2>/dev/null && kill -KILL "$pid"
    wait "$pid"
    local rc=$?
    kill -KILL -- "-$pid" 2>/dev/null
    return "$rc"
}

mkdir -p "$h/${fx}-oldold/t3home" "$h/${fx}-backup" "$h/${ot}-abc123" "$h/unrelated" || fail "planting folders"
touch "$h/${fx}-oldold/payload" "$h/unrelated/keep"
touch -t 202001010000 "$h/${fx}-oldold" "$h/${fx}-backup"
old="$h/${fx}-oldold"
backup="$h/${fx}-backup"

echo "1. run A, then SIGKILL"
start_suite
killed=""
for _ in $(seq 1 150); do
    killed="$(new_folder "$old" "$backup")" && [ -d "$killed/home" ] && break
    sleep 0.1
done
{ [ -n "$killed" ] && [ -d "$killed/home" ]; } || { kill -KILL -- "-$pid" 2>/dev/null; fail "run A never set up its folder"; }
kill -KILL -- "-$pid"
wait "$pid" 2>/dev/null
echo "   run A's folder after SIGKILL: $(there "$killed")"
[ "$(there "$killed")" = present ] || fail "SIGKILL did not leave run A's folder, so the sweep has nothing to prove"

echo "2. run B, then TERM"
start_suite
own=""
for _ in $(seq 1 150); do
    own="$(new_folder "$old" "$backup" "$killed")" && break
    sleep 0.1
done
[ -n "$own" ] || { kill -KILL "$pid" 2>/dev/null; fail "run B never made its folder"; }
kill -TERM "$pid"
wait_for_exit
rc=$?
echo "   run B after TERM: exit $rc"
echo "   run B's folder: $(there "$own")"
echo "   run A's folder: $(there "$killed"), an idle old-style folder: $(there "$old")"
echo "   unrelated: $(there "$h/${ot}-abc123") $(there "$h/unrelated/keep") $(there "$h/${fx}-backup")"

[ "$rc" = 143 ] || fail "run B did not end on the TERM"
[ "$(there "$own")" = gone ] || fail "the TERM-killed run left its folder behind"
[ "$(there "$killed")$(there "$old")" = gonegone ] || fail "run B did not sweep the abandoned folders"
[ "$(there "$h/${ot}-abc123")$(there "$h/unrelated/keep")$(there "$h/${fx}-backup")" = presentpresentpresent ] || fail "an unrelated folder was touched"
echo "EVIDENCE-CLAIM holds"
