#!/usr/bin/env bash
# evidence: Rows tl1 and dr6 of the chief waiter test no longer depend on how fast the machine stops a waiter: a slow stop leaves tl1 at one tick, and a claim left by an earlier row's waiter is not counted by dr6.
# verify: fix
# mutate: scripts/handover/chief-kit/test-chief-wait.sh::export TICK_STATE_DIR="$WORK/dr6-state"
# not-shown: the 20 consecutive suite runs under one busy process per core, which need a test VM (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit="$PWD/scripts/handover/chief-kit"
src="$kit/test-chief-wait.sh"
[ -f "$src" ] || fail "no waiter suite at this ref"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ev-13196.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

# shellcheck disable=SC2016,SC2028
{
    awk '/^ws_fleet\(\) \{/ { exit } { print }' "$src"
    echo 'reset_stub'
    awk '/^tl_line\(\) \{/ { on = 1 } /^if \[ "\$\{1:-\}" = --ticklog-only \]/ { on = 0 } on' "$src" |
        sed 's/^    stop_waiter "\$WPID"$/    sleep 3; stop_waiter "$WPID"/'
    awk '/^dr_tick\(\) \{/ { on = 1 } /^dr_today=/ { on = 0 } on' "$src" |
        sed '/check "(dr6) one claim file/i : > "$WORK/dr-state/drift-wake-stray.0000-00-00"'
    echo 'printf "%d failure(s)\n" "$fails"; [ "$fails" -eq 0 ]'
} > "$tmp/slice.sh"

grep -q 'sleep 3; stop_waiter' "$tmp/slice.sh" || fail "the slow stop was not injected"
grep -q 'drift-wake-stray' "$tmp/slice.sh" || fail "the stray claim was not injected"

sed "s|^HERE=.*|HERE='$kit'|" "$tmp/slice.sh" > "$tmp/run.sh"
out="$(bash "$tmp/run.sh" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '\((tl1|dr6)\)|failure'

grep -q '^PASS: (tl1) its count over 24 h' <<< "$out" || fail "tl1 counted more than one tick after a slow stop"
grep -qx 'PASS: (dr6) one claim file for the bucket and day' <<< "$out" || fail "dr6 counted a claim another row's waiter left"
[ "$rc" -eq 0 ] || fail "another tl or dr row failed"
echo "EVIDENCE-CLAIM holds"
