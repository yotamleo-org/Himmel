#!/usr/bin/env bash
# test-launches-parallel.sh - exercises launches-parallel.sh with stub launchers; T5 runs the real usage-preflight.sh.
# Promise: a wave of headed launchers started through one call runs in parallel up to --fan-out, reports one ordered line each, and at cap-1 admits exactly one worker because only usage-preflight.sh decides.
# Run: bash scripts/handover/chief-kit/test-launches-parallel.sh
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SUT="$HERE/launches-parallel.sh"
PREFLIGHT="$REPO/scripts/lib/usage-preflight.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "ok - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected [$2] got [$3]"; fi; }

W="$(mktemp -d -t launches-parallel.XXXXXX)" || { echo "FAIL - could not create scratch dir" >&2; exit 1; }
[ -n "$W" ] && [ -d "$W" ] || { echo "FAIL - mktemp returned an invalid scratch dir" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
unset FLEET_LAUNCH_WORKER_INTENT FLEET_LAUNCH_ATTEMPT FLEET_LAUNCH_DOC FLEET_LAUNCH_MANIFEST \
  HIMMEL_CONSOLE_LEG WORKER_SESSION_PROFILE WORKER_SESSION_DOC WORKER_SESSION_ATTEMPT_ID HIMMEL_CONSOLE_NAME
export HOME="$W/home"; mkdir -p "$HOME/.himmel"

printf '#!/bin/sh\necho 4242\n' > "$W/pgrep"; chmod +x "$W/pgrep"
export PGREP_CMD="$W/pgrep"

now() { python3 -c 'import time; print("%.3f" % time.time())'; }
elapsed() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.2f", b - a }'; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }

mk_stub() {
  local dir="$1" label="$2" mode="$3" arg="${4:-}" f stem log
  mkdir -p "$dir"; f="$dir/launch-$label.sh"; stem="stem-$label"; log="$dir/$stem.log"
  {
    echo '#!/usr/bin/env bash'
    case "$mode" in
      ok)
        echo "sleep ${arg:-0}"
        echo "echo \"\$(date +%F_%T) LAUNCH-START $stem epoch=\$(date +%s)\" >> '$log'"
        echo "echo \"\$(date +%F_%T) LAUNCH-OK $stem\" >> '$log'"
        echo "echo 'fired sig-$stem log=$log'" ;;
      refuse)
        echo "echo '$arg'"
        echo "echo 'REFUSED sig-$stem rc=10'"
        echo "exit 10" ;;
      nofired) echo "exit 0" ;;
      bare1) echo "exit 1" ;;
      marker) echo "touch '$dir/marker'"; echo "echo 'fired sig-$stem log=$log'" ;;
      noconfirm)
        echo "echo \"\$(date +%F_%T) LAUNCH-START $stem epoch=\$(date +%s)\" >> '$log'"
        echo "echo 'fired sig-$stem log=$log'" ;;
      slot)
        echo "d='$arg'; i=1; while ! mkdir \"\$d/s\$i\" 2>/dev/null; do i=\$((i + 1)); done"
        echo "echo \"\$(ls \"\$d\" | grep -c '^s')\" >> \"\$d/counts\""
        echo "sleep 0.3"
        echo "rmdir \"\$d/s\$i\""
        echo "echo \"\$(date +%F_%T) LAUNCH-START $stem epoch=\$(date +%s)\" >> '$log'"
        echo "echo \"\$(date +%F_%T) LAUNCH-OK $stem\" >> '$log'"
        echo "echo 'fired sig-$stem log=$log'" ;;
      pf)
        echo "t=\$(env FLEET_CAP_OK=\"\${STUB_CAP_OK:-}\" CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_CALLER_PID=$$ CADENCE_USAGE_WORKER=HIMMEL-t9${label#t}-pf \\"
        echo "  HIMMEL_FLEET_CAP=4 HIMMEL_FLEET_SLOTS=\"\$STUB_SLOTS\" FLEET_PS_CMD='$arg/ps3/ps' FLEET_PROC='$arg/ps3/proc' \\"
        echo "  CADENCE_USAGE_CACHE='$arg/c.json' CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_LEDGER='$arg/ledger.jsonl' \\"
        echo "  bash '$PREFLIGHT' </dev/null 2>>'$arg/err.log')"
        echo "case \"\$t\" in"
        echo "  PROCEED)"
        echo "    echo \"\$(date +%F_%T) LAUNCH-START $stem epoch=\$(date +%s)\" >> '$log'"
        echo "    echo \"\$(date +%F_%T) LAUNCH-OK $stem\" >> '$log'"
        echo "    echo 'fired sig-$stem log=$log'; exit 0 ;;"
        echo "  *) echo \"launch refused (\$t)\"; echo 'REFUSED sig-$stem rc=10'; exit 10 ;;"
        echo "esac" ;;
    esac
  } > "$f"
  chmod +x "$f"
}

if [ ! -f "$SUT" ]; then
  fail "launches-parallel.sh is missing ($SUT)"
  echo "launches-parallel: $PASS passed, $FAIL failed"; exit 1
fi

d="$W/t1"
for n in a b c d; do mk_stub "$d" "t1$n" ok 1; done
t0="$(now)"; out="$(bash "$SUT" --fan-out 4 "$d"/launch-t1a.sh "$d"/launch-t1b.sh "$d"/launch-t1c.sh "$d"/launch-t1d.sh 2>&1)"; rc=$?; t1="$(now)"
par="$(elapsed "$t0" "$t1")"
t0="$(now)"; for n in a b c d; do bash "$d/launch-t1$n.sh" >/dev/null 2>&1; done; t1="$(now)"
ser="$(elapsed "$t0" "$t1")"
check "T1: four 1 s launchers all report OK, exit 0" "4 0" "$(printf '%s\n' "$out" | grep -c '^OK ') $rc"
lt "$par" 2 && pass "T1: one call at --fan-out 4 took ${par}s (< 2 s)" || fail "T1: parallel took ${par}s, not under 2 s"
lt 3.99 "$ser" && pass "T1: the same four one after another took ${ser}s (>= 4 s)" || fail "T1: serial took ${ser}s, expected at least 4 s"

d="$W/t2"; mkdir -p "$d/slots"
args=""; for n in 1 2 3 4 5 6 7 8; do mk_stub "$d" "t2$n" slot "$d/slots"; args="$args $d/launch-t2$n.sh"; done
# shellcheck disable=SC2086
out="$(bash "$SUT" --fan-out 2 $args 2>&1)"; rc=$?
max="$(sort -n "$d/slots/counts" | tail -n 1)"
check "T2: eight launchers at --fan-out 2 all OK" "8 0" "$(printf '%s\n' "$out" | grep -c '^OK ') $rc"
check "T2: at most 2 in flight, and 2 were reached" "2" "$max"

d="$W/t3"
mk_stub "$d" t3a ok; mk_stub "$d" t3b refuse "fleet-size cap reached"; mk_stub "$d" t3c nofired; mk_stub "$d" t3d ok
out="$(bash "$SUT" "$d/launch-t3a.sh" "$d/launch-t3b.sh" "$d/launch-t3c.sh" "$d/launch-t3d.sh" 2>&1)"; rc=$?
check "T3: four lines, input order, failures isolated, exit 1" \
  "OK t3a stem-t3a pid=4242|FAIL t3b rc=10 fleet-size cap reached|FAIL t3c no fired line|OK t3d stem-t3d pid=4242|1" \
  "$(printf '%s\n' "$out" | paste -sd '|' -)|$rc"

d="$W/t3b"; mk_stub "$d" t3e bare1
out="$(bash "$SUT" "$d/launch-t3e.sh" 2>&1)"; rc=$?
check "T3b: exit 1 with no REFUSED line reports the exit-code reason" "FAIL t3e rc=1 exit 1|1" "$out|$rc"

d="$W/t3c"; mk_stub "$d" t3f noconfirm
out="$(bash "$SUT" --confirm-secs 1 "$d/launch-t3f.sh" 2>&1)"; rc=$?
case "$out" in "FAIL t3f unconfirmed "*) pass "T3c: a launch that never confirms is a FAIL line" ;; *) fail "T3c: got [$out]" ;; esac
check "T3c: exit 1" "1" "$rc"

d="$W/t4"; mk_stub "$d" t4a marker; mk_stub "$d" t4b marker
cp "$d/launch-t4b.sh" "$d/notalauncher.sh"
bash "$SUT" "$d/launch-t4a.sh" "$d/launch-t4b.sh" "$d/launch-t4a.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$d/marker" ]; } && pass "T4: a repeated path exits $rc and starts nothing" || fail "T4: repeated path rc=$rc marker=$(ls "$d")"
bash "$SUT" "$d/launch-t4a.sh" "$d/notalauncher.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$d/marker" ]; } && pass "T4: a path not named launch-*.sh exits $rc and starts nothing" || fail "T4: bad name rc=$rc marker=$(ls "$d")"
bash "$SUT" "$d/launch-t4a.sh" "$d/launch-missing.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$d/marker" ]; } && pass "T4: a missing path exits $rc and starts nothing" || fail "T4: missing rc=$rc marker=$(ls "$d")"
bash "$SUT" "$d/launch-t4a.sh" "$d/../t4/launch-t4a.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$d/marker" ]; } && pass "T4: the same launcher spelled two ways exits $rc and starts nothing" || fail "T4: respelled duplicate rc=$rc marker=$(ls "$d")"
bash "$SUT" >/dev/null 2>&1; check "T4: no launcher is a usage error (exit 2)" 2 "$?"
bash "$SUT" --fan-out 0 "$d/launch-t4a.sh" >/dev/null 2>&1; check "T4: --fan-out 0 is a usage error (exit 2)" 2 "$?"
[ ! -e "$d/marker" ] && pass "T4: usage errors start nothing" || fail "T4: a launcher ran on a usage error"

f="$W/t5"; mkdir -p "$f"
export HIMMEL_POLICY_FOLLOWS_HOME=1
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-launches-parallel-test"}}' > "$HOME/.claude.json"
printf '{"policy":{"HIMMEL_FLEET_CAP":4}}\n' > "$HOME/.himmel/config.json"
# shellcheck source=../../lib/usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
printf '{"five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s,"account":"%s"}' "$(date +%s)" "$(current_account_hash)" > "$f/c.json"
mkdir -p "$f/ps3/proc"; : > "$f/ps3/ps.data"
for p in 9001 9002 9003; do
  printf '%s %s\n' "$p" "--model claude-opus-5 -n HIMMEL-t100$p-worker load doc" >> "$f/ps3/ps.data"
  mkdir -p "$f/ps3/proc/$p"; printf '%s' claude > "$f/ps3/proc/$p/comm"
done
printf '%s\n' '#!/usr/bin/env bash' "cat '$f/ps3/ps.data'" > "$f/ps3/ps"; chmod +x "$f/ps3/ps"
args=""; for n in 1 2 3 4; do mk_stub "$f" "t5$n" pf "$f"; args="$args $f/launch-t5$n.sh"; done
t5_round() {
  local o r s
  s="$(mktemp -d "$f/slots.$1.XXXXXX")" || { echo "0 0 mktemp-failed"; return 0; }
  # shellcheck disable=SC2086
  o="$(STUB_SLOTS="$s" STUB_CAP_OK="${2:-}" bash "$SUT" $args 2>&1)"; r=$?
  echo "$(printf '%s\n' "$o" | grep -c '^OK ') $(printf '%s\n' "$o" | grep -c '^FAIL t5. rc=10 ') $r"
}
for round in 1 2 3 4 5; do
  res="$(t5_round "$round")"
  check "T5: round $round at cap-1 admits exactly one launcher (1 OK, 3 FAIL rc=10, exit 1)" "1 3 1" "$res"
done
res="$(t5_round c 1)"
check "T5c: with FLEET_CAP_OK=1 all four launch (4 OK, 0 FAIL, exit 0)" "4 0 0" "$res"
[ "$res" != "1 3 1" ] && pass "T5c: the T5 assertion fails when admission is bypassed" || fail "T5c: the bypass round still matched the T5 result"

if grep -nE 'FLEET_|CADENCE_USAGE_|himmel-fleet|SLOTS' "$SUT" >/dev/null; then
  fail "I2: launches-parallel.sh names admission state: $(grep -nE 'FLEET_|CADENCE_USAGE_|himmel-fleet|SLOTS' "$SUT")"
else pass "I2: launches-parallel.sh names no FLEET_/CADENCE_USAGE_/himmel-fleet/SLOTS"; fi

echo "launches-parallel: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
