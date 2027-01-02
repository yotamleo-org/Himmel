#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-ledger-drift.sh — scripts/ci/ledger-drift.sh: packs the suite
# seconds measured in recent green main shell-unit runs with a duration ledger.
# Platform guard: bash-only; Linux CI is the caller.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

SRC_ROOT="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
LD="$SRC_ROOT/scripts/ci/ledger-drift.sh"
FX="$RST_FIXTURE_DIR/fixtures/ledger-drift"

if [ ! -f "$LD" ]; then
  fail "missing scripts/ci/ledger-drift.sh"
  rst_tally
fi

echo "== LD1: a stale ledger flags drift =="
out=$(bash "$LD" --logs "$FX" --ledger "$FX/stale-ledger.tsv" 2>&1); rc=$?
ratio=$(sed -n 's/.*slowest\/floor=\([0-9.]*\).*/\1/p' <<< "$out")
if [ "$rc" -eq 1 ] && grepq "$out" -F 'DRIFT' && [ -n "$ratio" ] && awk -v r="$ratio" 'BEGIN { exit !(r > 1.3) }'; then
  pass "LD1: stale ledger -> rc 1, DRIFT, slowest/floor=$ratio"
else
  fail "LD1: expected rc 1, DRIFT and slowest/floor above 1.3; rc=$rc out: $out"
fi

echo "== LD2: a matching ledger is clean =="
out=$(bash "$LD" --logs "$FX" --ledger "$FX/matching-ledger.tsv" 2>&1); rc=$?
ratio2=$(sed -n 's/.*slowest\/floor=\([0-9.]*\).*/\1/p' <<< "$out")
if [ "$rc" -eq 0 ] && grepq "$out" -F 'OK' && [ -n "$ratio2" ] && awk -v r="$ratio2" 'BEGIN { exit !(r <= 1.3) }' \
   && grepq "$out" 'max/min=[0-9.]'; then
  pass "LD2: matching ledger -> rc 0, OK, slowest/floor=$ratio2, max/min printed"
else
  fail "LD2: expected rc 0, OK, slowest/floor at most 1.3 and a max/min; rc=$rc out: $out"
fi

echo "== LD3: the threshold decides =="
out=$(bash "$LD" --logs "$FX" --ledger "$FX/matching-ledger.tsv" --threshold 1.0 2>&1); rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'DRIFT'; then
  pass "LD3: the clean ledger flags at --threshold 1.0 (ratio $ratio2)"
else
  fail "LD3: expected rc 1 and DRIFT at --threshold 1.0; rc=$rc out: $out"
fi

echo "== LD4: no usable input is an error, not a pass =="
mkdir -p "$SUITE_LOCK_SANDBOX/empty" || fail "LD4: cannot create the empty log dir"
printf 'lint\tUNKNOWN STEP\t2026-10-23T09:31:30.0000000Z nothing here\n' > "$SUITE_LOCK_SANDBOX/empty/run-1.log" || fail "LD4: cannot write the no-timings log"
[ -s "$SUITE_LOCK_SANDBOX/empty/run-1.log" ] || fail "LD4: the no-timings log is empty, so exit 2 would prove nothing"
bash "$LD" --logs "$SUITE_LOCK_SANDBOX/empty" --ledger "$FX/matching-ledger.tsv" > /dev/null 2>&1; rc_a=$?
bash "$LD" --logs "$FX" --ledger "$SUITE_LOCK_SANDBOX/no-such-ledger.tsv" > /dev/null 2>&1; rc_b=$?
if [ "$rc_a" -eq 2 ] && [ "$rc_b" -eq 2 ]; then
  pass "LD4: a log with no suite timings and a missing ledger both exit 2"
else
  fail "LD4: expected rc 2 twice; no-timings rc=$rc_a missing-ledger rc=$rc_b"
fi

echo "== LD5: only shell-unit-shard lines count =="
mkdir -p "$SUITE_LOCK_SANDBOX/mixed" || fail "LD5: cannot create the mixed log dir"
cp "$FX"/run-*.log "$SUITE_LOCK_SANDBOX/mixed/" || fail "LD5: cannot copy the fixture logs"
printf 'lanes-and-trust-suites\tUNKNOWN STEP\t2026-10-23T09:31:30.0000000Z [PASS] scripts/ci/test-not-a-shard-job.sh (9000s)\n' >> "$SUITE_LOCK_SANDBOX/mixed/run-39927689757.log" || fail "LD5: cannot append the other-job line"
out_m=$(bash "$LD" --logs "$SUITE_LOCK_SANDBOX/mixed" --ledger "$FX/matching-ledger.tsv" 2>&1); rc_m=$?
out_c=$(bash "$LD" --logs "$FX" --ledger "$FX/matching-ledger.tsv" 2>&1)
if [ "$rc_m" -eq 0 ] && [ "$out_m" = "$out_c" ]; then
  pass "LD5: a 9000s line from another job changes nothing"
else
  fail "LD5: another job's line moved the result; rc=$rc_m out: $out_m"
fi

echo "== LD5b: a non-Linux shard's lines are not counted =="
cp "$FX"/run-*.log "$SUITE_LOCK_SANDBOX/mixed/" || fail "LD5b: cannot copy the fixture logs"
printf 'shell-unit-shard (macos-latest, 1)\tUNKNOWN STEP\t2026-10-23T09:31:30.0000000Z [PASS] scripts/ci/test-not-linux.sh (9000s)\n' >> "$SUITE_LOCK_SANDBOX/mixed/run-39927689757.log" || fail "LD5b: cannot append the macos line"
out_o=$(bash "$LD" --logs "$SUITE_LOCK_SANDBOX/mixed" --ledger "$FX/matching-ledger.tsv" 2>&1); rc_o=$?
if [ "$rc_o" -eq 0 ] && [ "$out_o" = "$out_c" ]; then
  pass "LD5b: a 9000s macos shard line changes nothing"
else
  fail "LD5b: a macos shard line moved the result; rc=$rc_o out: $out_o"
fi

echo "== LD5c: no awk integer constant past 2^31 (mawk clamps %d there) =="
big_constants() {
  grep -nE '(^|[^0-9.])[0-9]{10,}([^0-9]|$)' "$1" | grep -vE '^[0-9]+:[[:space:]]*#' | awk -F: '{ n = $0; sub(/^[0-9]+:/, "", n); while (match(n, /[0-9]{10,}/)) { if (substr(n, RSTART, RLENGTH) + 0 > 2147483647) print $1 ": " substr(n, RSTART, RLENGTH); n = substr(n, RSTART + RLENGTH) } }'
}
printf 'key = sprintf("%%012d", 999999999999 - c)\nok = 1000000000 - c\n' > "$SUITE_LOCK_SANDBOX/planted.sh" || fail "LD5c: cannot write the planted file"
planted=$(big_constants "$SUITE_LOCK_SANDBOX/planted.sh")
big=$(big_constants "$LD")
if [ -z "$planted" ]; then
  fail "LD5c: the scan missed a planted 999999999999, so it proves nothing"
elif [ -z "$big" ]; then
  pass "LD5c: the scan flags a planted 999999999999; ledger-drift.sh holds no integer constant above 2147483647"
else
  fail "LD5c: constants past 2^31 in ledger-drift.sh: $big"
fi

echo "== LD5d: a suite that passed on retry ([FLAKE]) is counted =="
cp "$FX"/run-*.log "$SUITE_LOCK_SANDBOX/mixed/" || fail "LD5d: cannot copy the fixture logs"
printf 'shell-unit-shard (ubuntu-latest, 1)\tUNKNOWN STEP\t2026-10-23T09:31:30.0000000Z [FLAKE] scripts/ci/test-flaky-fixture.sh (first run rc=1, passed on retry, 90s)\n' >> "$SUITE_LOCK_SANDBOX/mixed/run-39927689757.log" || fail "LD5d: cannot append the FLAKE line"
out_f=$(bash "$LD" --logs "$SUITE_LOCK_SANDBOX/mixed" --ledger "$FX/matching-ledger.tsv" 2>&1)
n_c=$(sed -n 's/.* suites=\([0-9]*\) .*/\1/p' <<< "$out_c")
n_f=$(sed -n 's/.* suites=\([0-9]*\) .*/\1/p' <<< "$out_f")
if [ -n "$n_c" ] && [ -n "$n_f" ] && [ "$n_f" -eq $((n_c + 1)) ]; then
  pass "LD5d: a [FLAKE] line adds its suite ($n_c -> $n_f)"
else
  fail "LD5d: expected one more suite from a [FLAKE] line; clean=$n_c with-flake=$n_f"
fi

echo "== LD5q: a failing quarantined suite ([QUARANTINE]) is counted =="
mkdir -p "$SUITE_LOCK_SANDBOX/quar" || fail "LD5q: cannot create the quarantine dir"
cp "$FX"/run-*.log "$SUITE_LOCK_SANDBOX/quar/" || fail "LD5q: cannot copy the fixture logs"
printf 'shell-unit-shard (ubuntu-latest, 1)\tRun bash scripts/ci/home-canary.sh --shard 12/20 .\t2026-10-31T05:07:48.7271309Z [QUARANTINE] scripts/handover/chief-kit/test-chief-wait-b.sh (rc=1, 499s) — tier quarantine, not failing the run\n' >> "$SUITE_LOCK_SANDBOX/quar/run-39927689757.log" || fail "LD5q: cannot append the QUARANTINE line"
out_q=$(bash "$LD" --logs "$SUITE_LOCK_SANDBOX/quar" --ledger "$FX/matching-ledger.tsv" 2>&1)
n_q=$(sed -n 's/.* suites=\([0-9]*\) .*/\1/p' <<< "$out_q")
if [ -n "$n_c" ] && [ -n "$n_q" ] && [ "$n_q" -eq $((n_c + 1)) ]; then
  pass "LD5q: a [QUARANTINE] line adds its suite ($n_c -> $n_q)"
else
  fail "LD5q: expected one more suite from a [QUARANTINE] line; clean=$n_c with-quarantine=$n_q"
fi
mkdir -p "$SUITE_LOCK_SANDBOX/quar1" || fail "LD5q: cannot create the one-suite dir"
tail -n 1 "$SUITE_LOCK_SANDBOX/quar/run-39927689757.log" > "$SUITE_LOCK_SANDBOX/quar1/run-1.log" || fail "LD5q: cannot write the one-suite log"
out_q1=$(bash "$LD" --logs "$SUITE_LOCK_SANDBOX/quar1" --ledger "$FX/matching-ledger.tsv" --shards 1 2>&1); rc_q1=$?
if [ "$rc_q1" -eq 0 ] && grepq "$out_q1" -F 'suites=1 shards=1 slowest=499s'; then
  pass "LD5q: a lone [QUARANTINE] line is measured at its 499 s"
else
  fail "LD5q: expected suites=1 shards=1 slowest=499s from a lone [QUARANTINE] line with rc 0; rc=$rc_q1 got: $out_q1"
fi

echo "== LD7: no ledger row is above 900s, 75% of the 1200s cap the longest suites get (1350s for test-review-panel.sh, 75% of its 1800s cap) =="
LD7_CEILING=900
LD7_PANEL_SUITE=scripts/eval/review-panel/test-review-panel.sh
LD7_PANEL_CEILING=1350
ledger_over_ceiling() {
  awk -F'\t' -v ceil="$LD7_CEILING" -v psuite="$LD7_PANEL_SUITE" -v pceil="$LD7_PANEL_CEILING" '/^[[:space:]]*(#|$)/ { next } { c = ($1 == psuite) ? pceil : ceil } $2 + 0 > c { print $1 "\t" $2; bad = 1 } END { exit bad }' "$1"
}
printf 'scripts/test-adopt.sh\t969\n' > "$SUITE_LOCK_SANDBOX/over-ceiling.tsv" || fail "LD7: cannot write the control ledger"
printf '%s\t1351\n' "$LD7_PANEL_SUITE" > "$SUITE_LOCK_SANDBOX/over-panel.tsv" || fail "LD7: cannot write the review-panel control ledger"
printf 'scripts/test-adopt.sh\t1295\n' > "$SUITE_LOCK_SANDBOX/other-1295.tsv" || fail "LD7: cannot write the other-suite control ledger"
if ledger_over_ceiling "$SUITE_LOCK_SANDBOX/over-ceiling.tsv" >/dev/null; then
  fail "LD7: the control ledger (test-adopt.sh at 969s) was accepted"
elif ledger_over_ceiling "$SUITE_LOCK_SANDBOX/over-panel.tsv" >/dev/null; then
  fail "LD7: the control ledger (test-review-panel.sh at 1351s) was accepted"
elif ledger_over_ceiling "$SUITE_LOCK_SANDBOX/other-1295.tsv" >/dev/null; then
  fail "LD7: the control ledger (another suite at 1295s) was accepted"
elif over=$(ledger_over_ceiling "$SRC_ROOT/scripts/ci/suite-durations.tsv"); then
  pass "LD7: the three control rows are refused and the committed ledger has no row above its ceiling (${LD7_CEILING}s, ${LD7_PANEL_CEILING}s for review-panel)"
else
  fail "LD7: committed ledger rows above ${LD7_CEILING}s: $over"
fi

echo "== LD8: --no-row lists the suites a list does not name =="
NR="$SUITE_LOCK_SANDBOX/no-row"
mkdir -p "$NR" || fail "LD8: cannot make the fixture dir"
printf 'scripts/x/%s\n' test-both.sh test-no-tier.sh test-no-dur.sh test-neither.sh helper.sh > "$NR/tracked"
printf '# fixture tiers\nscripts/x/test-both.sh\tlocal\tx\nscripts/x/test-no-dur.sh\tlocal\tx\n' > "$NR/tiers.tsv"
printf '# fixture ledger\nscripts/x/test-both.sh\t10\nscripts/x/test-no-tier.sh\t30\n' > "$NR/ledger.tsv"
out=$(bash "$LD" --no-row --ledger "$NR/ledger.tsv" --tiers "$NR/tiers.tsv" --tracked "$NR/tracked" 2>&1); rc=$?
if [ "$rc" -eq 0 ] \
   && grepq "$out" -x 'ledger-drift: no-row scripts/x/test-no-tier.sh tier=pr tier-row=no duration-row=yes seconds=30' \
   && grepq "$out" -x 'ledger-drift: no-row scripts/x/test-no-dur.sh tier=local tier-row=yes duration-row=no seconds=10' \
   && grepq "$out" -x 'ledger-drift: no-row scripts/x/test-neither.sh tier=pr tier-row=no duration-row=no seconds=10' \
   && grepq "$out" -x 'ledger-drift: no-row count=3 no-tier-row=2 no-duration-row=2 untiered-seconds=40' \
   && ! grepq "$out" -F 'test-both.sh' && ! grepq "$out" -F 'helper.sh'; then
  pass "LD8: --no-row lists three suites, a no-row suite at tier pr, with the untiered cost"
else
  fail "LD8: rc=$rc out: $out"
fi

echo "== LD8b: --no-row refuses to count from an unreadable tier file =="
out=$(bash "$LD" --no-row --ledger "$NR/ledger.tsv" --tiers "$NR/absent.tsv" --tracked "$NR/tracked" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && ! grepq "$out" -F 'count='; then
  pass "LD8b: unreadable tier file -> rc 2, no count"
else
  fail "LD8b: rc=$rc out: $out"
fi

echo "== LD9: the cadence run prints the list and keeps its verdict =="
for pair in "stale-ledger.tsv:1:DRIFT" "matching-ledger.tsv:0:OK"; do
  f=${pair%%:*}; v=${pair##*:}; want=${pair#*:}; want=${want%%:*}
  out=$(bash "$LD" --logs "$FX" --ledger "$FX/$f" --tiers "$NR/tiers.tsv" --tracked "$NR/tracked" 2>&1); rc=$?
  if [ "$rc" -eq "$want" ] && grepq "$out" -F "$v" && grepq "$out" -E '^ledger-drift: no-row count=[0-9]+ ' \
     && grepq "$out" -F 'no-row scripts/x/test-neither.sh tier=pr'; then
    pass "LD9: $f -> rc $want, $v, and the no-row list"
  else
    fail "LD9: $f: want rc $want, $v and the list; rc=$rc out: $out"
  fi
done
out=$(bash "$LD" --logs "$FX" --ledger "$FX/matching-ledger.tsv" --tiers "$NR/absent.tsv" --tracked "$NR/tracked" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'ledger-drift: OK'; then
  pass "LD9: a list that cannot be computed leaves the drift verdict alone"
else
  fail "LD9: unreadable tier file changed the verdict: rc=$rc out: $out"
fi

echo "== LD10: the REFRESH command adds a suite with no row =="
RH="$SUITE_LOCK_SANDBOX/refresh"
mkdir -p "$RH/logs" || fail "LD10: cannot create the refresh sandbox"
job=$(printf 'shell-unit-shard (ubuntu-latest, 12)\trun\t2026-01-01T00:00:00Z')
for i in 1 2 3; do
  { printf '%s [PASS] scripts/x/test-neither.sh (7s)\n' "$job"
    printf '%s [QUARANTINE] scripts/x/test-quar.sh (rc=1, 499s) - tier quarantine\n' "$job"
    printf '%s [FLAKE] scripts/x/test-retry.sh (first run rc=1, passed on retry, 90s)\n' "$job"; } > "$RH/logs/run-$i.log"
done
printf 'scripts/x/test-other.sh\t100\n' > "$RH/ledger.tsv"
names_of() { cat "$@" 2>/dev/null | grep -oE 'scripts/[^[:space:]]+\.(sh|mjs)' | sort -u; }
names_of "$RH/ledger.tsv" "$RH/logs"/*.log > "$RH/tracked"
out=$(bash "$LD" --tracked "$RH/tracked" --renew "$RH/new.tsv" --logs "$RH/logs" --ledger "$RH/ledger.tsv" 2>&1); rc=$?
got=$(grep -E '^scripts/x/test-(neither|quar|retry)\.sh' "$RH/new.tsv" 2>/dev/null)
if [ "$rc" -eq 0 ] && grep -q '^#   bash scripts/ci/ledger-drift\.sh --renew ' "$SRC_ROOT/scripts/ci/suite-durations.tsv" \
   && [ "$got" = "$(printf 'scripts/x/test-neither.sh\t7\nscripts/x/test-quar.sh\t499\nscripts/x/test-retry.sh\t90')" ]; then
  pass "LD10: the command the header names adds the rows, quarantined and retried ones too"
else
  fail "LD10: rc=$rc rows '$got' out: $out"
fi

echo "== LD11: a ledger renewed from them balances the runs behind the red 2026-11-25 check =="
FX11="$RST_FIXTURE_DIR/fixtures/ledger-drift-2026-11-25"
out=$(bash "$LD" --logs "$FX11" --ledger "$FX11/stale-ledger.tsv" 2>&1); rc_stale=$?
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SRC_ROOT/scripts/lib/prim.sh"
dir11=$(tmpdir) || { fail "LD11: no scratch directory"; rst_tally; }
now11="$dir11/ledger.tsv"
names_of "$FX11/stale-ledger.tsv" "$FX11"/*.log > "$dir11/tracked"
bash "$LD" --tracked "$dir11/tracked" --renew "$now11" --logs "$FX11" --ledger "$FX11/stale-ledger.tsv" > /dev/null 2>&1 || fail "LD11: the ledger was not renewed from the runs"
out_now=$(bash "$LD" --logs "$FX11" --ledger "$now11" 2>&1); rc_now=$?
rm -rf "$dir11"
ratio_now=$(sed -n 's/.*slowest\/floor=\([0-9.]*\).*/\1/p' <<< "$out_now")
if [ "$rc_stale" -ne 1 ]; then
  fail "LD11: control: the 2026-11-14 ledger on the red run's logs should flag DRIFT (rc 1); rc=$rc_stale $(grep -F 'slowest/floor' <<< "$out")"
elif [ "$rc_now" -eq 0 ] && grepq "$out_now" -F 'ledger-drift: OK' && [ -n "$ratio_now" ]; then
  pass "LD11: the 2026-11-14 ledger flags DRIFT on the red run's logs; the one renewed from them balances them at slowest/floor=$ratio_now"
else
  fail "LD11: the renewed ledger does not balance the red run's logs; rc=$rc_now $(grep -F 'slowest/floor' <<< "$out_now")"
fi

echo "== LD12: a PR-shaped run replays at its own shard count and counts its retries =="
PR="$SUITE_LOCK_SANDBOX/pr"
mkdir -p "$PR/retry" "$PR/clean" || fail "LD12: cannot create the PR fixture dirs"
for i in $(seq 1 40); do printf 'scripts/x/test-%02d.sh\t100\n' "$i"; done > "$PR/ledger.tsv"
pr_log() {
  local flake_sec=$1 i n line
  for i in $(seq 1 40); do
    n=$(( (i - 1) % 20 + 1 ))
    if [ "$i" -eq 1 ] && [ "$flake_sec" -gt 0 ]; then
      line="[FLAKE] scripts/x/test-01.sh (first run rc=1, passed on retry, ${flake_sec}s)"
    else
      line=$(printf '[PASS] scripts/x/test-%02d.sh (100s)' "$i")
    fi
    printf 'shell-unit-shard (ubuntu-latest, %d)\trun\t2026-12-18T00:00:00Z %s\n' "$n" "$line"
  done
}
pr_log 250 > "$PR/retry/run-1.log"
pr_log 0 > "$PR/clean/run-1.log"
out_r=$(bash "$LD" --logs "$PR/retry" --ledger "$PR/ledger.tsv" --tiers "$NR/tiers.tsv" --tracked "$NR/tracked" 2>&1); rc_r=$?
out_r8=$(bash "$LD" --logs "$PR/retry" --ledger "$PR/ledger.tsv" --shards 8 --tiers "$NR/tiers.tsv" --tracked "$NR/tracked" 2>&1); rc_r8=$?
out_k=$(bash "$LD" --logs "$PR/clean" --ledger "$PR/ledger.tsv" --tiers "$NR/tiers.tsv" --tracked "$NR/tracked" 2>&1); rc_k=$?
if [ "$rc_r" -eq 1 ] && grepq "$out_r" -F 'shards=20 ' && grepq "$out_r" -F 'DRIFT' && grepq "$out_r" -F 'retries=1 retry-seconds=150s'; then
  pass "LD12: the retried 20-shard run -> rc 1, DRIFT at shards=20, retries=1 retry-seconds=150s"
else
  fail "LD12: expected rc 1, shards=20, DRIFT and retries=1 retry-seconds=150s; rc=$rc_r out: $out_r"
fi
if [ "$rc_r8" -eq 0 ] && grepq "$out_r8" -F 'shards=8 ' && grepq "$out_r8" -F 'ledger-drift: OK'; then
  pass "LD12: the same logs replayed at 8 shards pass, the drift a fixed 8 missed"
else
  fail "LD12: expected rc 0 and OK at --shards 8; rc=$rc_r8 out: $out_r8"
fi
if [ "$rc_k" -eq 0 ] && grepq "$out_k" -F 'shards=20 ' && grepq "$out_k" -F 'retries=0 retry-seconds=0s' && grepq "$out_k" -F 'ledger-drift: OK'; then
  pass "LD12: the retry-free 20-shard control -> rc 0, OK, retries=0"
else
  fail "LD12: expected rc 0, shards=20, OK and retries=0 on the control; rc=$rc_k out: $out_k"
fi

FXR="$RST_FIXTURE_DIR/fixtures/ledger-drift-renew"
RN="$SUITE_LOCK_SANDBOX/renew"
mkdir -p "$RN" || fail "LD13: cannot create the renew sandbox"
row_of() { awk -F'\t' -v k="$2" '$1 == k { print $2 }' "$1" 2>/dev/null; }
rows_in() { grep -vcE '^[[:space:]]*(#|$)' "$1" 2>/dev/null; }
rows_of() { grep -vE '^[[:space:]]*#' "$1" 2>/dev/null; }
rn_logs() {
  local dir=$1 path=$2 i=0 sec
  shift 2
  mkdir -p "$dir"
  for sec in "$@"; do
    i=$((i + 1))
    printf 'shell-unit-shard (ubuntu-latest, 1)\trun\t2026-01-01T00:00:00Z [PASS] %s (%ss)\n' "$path" "$sec" >> "$dir/run-$i.log"
  done
}
renew() {
  names_of "$3" "$2"/*.log > "$RN/tracked"
  [ -z "${4:-}" ] || sed -i.bak "\\|^$4\$|d" "$RN/tracked"
  bash "$LD" --tracked "$RN/tracked" --renew "$1" --logs "$2" --ledger "$3" 2>&1
}

echo "== LD13: --renew gives a row three times too low its median =="
out=$(renew "$RN/new.tsv" "$FXR" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/new.tsv" scripts/x/test-low.sh)" = 300 ] \
   && [ "$(row_of "$RN/new.tsv" scripts/x/test-steady.sh)" = 200 ] \
   && [ "$(row_of "$RN/new.tsv" scripts/x/test-pct-only.sh)" = 20 ] \
   && [ "$(row_of "$RN/new.tsv" scripts/x/test-sec-only.sh)" = 200 ] \
   && grepq "$out" -x 'ledger-drift: renew changed scripts/x/test-low.sh old=100 new=300' \
   && grepq "$out" -x 'ledger-drift: renew changed-rows=1' \
   && grepq "$out" -x 'ledger-drift: renew runs=1001 1002 1003 1004 1005' \
   && grepq "$out" -E '^ledger-drift: renew before slowest/floor=' \
   && grepq "$out" -E '^ledger-drift: renew after slowest/floor=' \
   && grep -qE '^#.*[0-9]{4}-[0-9]{2}-[0-9]{2}.*runs 1001 1002 1003 1004 1005' "$RN/new.tsv"; then
  pass "LD13: the low row takes the median 300, the three rows inside the bounds stay, runs and balance printed"
else
  fail "LD13: rc=$rc out: $out"
fi
if [ "$(rows_in "$RN/new.tsv")" = "$(rows_in "$FXR/ledger.tsv")" ] \
   && [ "$(rows_of "$RN/new.tsv" | cut -f1)" = "$(rows_of "$FXR/ledger.tsv" | cut -f1)" ]; then
  pass "LD13: the same suites in the same order before and after"
else
  fail "LD13: the suites or their order changed"
fi
out=$(renew "$RN/again.tsv" "$FXR" "$RN/new.tsv"); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -x 'ledger-drift: renew changed-rows=0' && [ "$(rows_of "$RN/again.tsv")" = "$(rows_of "$RN/new.tsv")" ] \
   && [ "$(grep -c '^#   Renewed ' "$RN/again.tsv")" = 1 ]; then
  pass "LD13: a second run over the same logs changes no row"
else
  fail "LD13: the second run moved a row; rc=$rc out: $out"
fi

echo "== LD24: a test that is gone leaves the renewed list, and its old times do not bring it back =="
out=$(renew "$RN/gone.tsv" "$FXR" "$FXR/ledger.tsv" scripts/x/test-steady.sh); rc=$?
if [ "$rc" -eq 0 ] && [ -z "$(row_of "$RN/gone.tsv" scripts/x/test-steady.sh)" ] \
   && [ "$(rows_of "$RN/gone.tsv")" = "$(rows_of "$RN/new.tsv" | grep -v '^scripts/x/test-steady\.sh')" ] \
   && grepq "$out" -x 'ledger-drift: renew gone scripts/x/test-steady.sh old=200'; then
  pass "LD24: the gone test has no row and is named, all other rows stand"
else
  fail "LD24: rc=$rc out: $out"
fi

echo "== LD14: two values are too few =="
rn_logs "$RN/two" scripts/x/test-low.sh 300 300 300
rn_logs "$RN/two" scripts/x/test-steady.sh 900 900
out=$(renew "$RN/two.tsv" "$RN/two" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/two.tsv" scripts/x/test-steady.sh)" = 200 ] \
   && grepq "$out" -x 'ledger-drift: renew too-few scripts/x/test-steady.sh values=2'; then
  pass "LD14: a suite with two values keeps its row and is named"
else
  fail "LD14: rc=$rc out: $out"
fi

echo "== LD15: only shell-unit-shard lines and shell suites count =="
mkdir -p "$RN/jobs" || fail "LD15: cannot create the log dir"
cp "$FXR"/run-*.log "$RN/jobs/" || fail "LD15: cannot copy the fixture logs"
for i in 1001 1002 1003 1004 1005; do
  printf '%s\trun\t2026-01-01T00:00:00Z [PASS] scripts/x/test-steady.sh (800s)\n' 'lanes-and-trust-suites' 'shell-unit-shard (macos-latest, 1)' >> "$RN/jobs/run-$i.log"
  printf 'shell-unit-shard (ubuntu-latest, 1)\trun\t2026-01-01T00:00:00Z [PASS] scripts/x/test-js.mjs (800s)\n' >> "$RN/jobs/run-$i.log"
done
out=$(renew "$RN/jobs.tsv" "$RN/jobs" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(rows_of "$RN/jobs.tsv")" = "$(rows_of "$RN/new.tsv")" ]; then
  pass "LD15: another job's lines and a .mjs suite change nothing"
else
  fail "LD15: rc=$rc out: $out"
fi

echo "== LD16: a log that cannot be read, or none that is usable, writes no list =="
mkdir -p "$RN/bad/run-9999.log" || fail "LD16: cannot create the unreadable log"
cp "$FXR"/run-*.log "$RN/bad/" || fail "LD16: cannot copy the fixture logs"
out=$(renew "$RN/bad.tsv" "$RN/bad" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$RN/bad.tsv" ] && grepq "$out" -F 'run-9999.log is not a readable log'; then
  pass "LD16: one log that cannot be read -> rc 2, no list"
else
  fail "LD16: unreadable log: rc=$rc out: $out"
fi
out=$(renew "$RN/none.tsv" "$SUITE_LOCK_SANDBOX/empty" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$RN/none.tsv" ] && grepq "$out" -F 'no suite timings'; then
  pass "LD16: logs with no timings -> rc 2, no list"
else
  fail "LD16: no usable log: rc=$rc out: $out"
fi
mkdir -p "$RN/nologs" || fail "LD16: cannot create the dir with no log"
out=$(renew "$RN/nologs.tsv" "$RN/nologs" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$RN/nologs.tsv" ] && grepq "$out" -F 'is not a readable log'; then
  pass "LD16: a dir with no log -> rc 2, no list"
else
  fail "LD16: no log: rc=$rc out: $out"
fi

echo "== LD17: even counts, one bound at a time, a suite with no row =="
rn_logs "$RN/even" scripts/x/test-low.sh 100 103 101 102
rn_logs "$RN/even" scripts/x/test-steady.sh 300 301 302 303
rn_logs "$RN/even" scripts/x/test-fresh.sh 70 70 70
out=$(renew "$RN/even.tsv" "$RN/even" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/even.tsv" scripts/x/test-steady.sh)" = 302 ] && [ "$(row_of "$RN/even.tsv" scripts/x/test-low.sh)" = 100 ]; then
  pass "LD17: four values give the mean of the middle two, rounded up (301.5 -> 302)"
else
  fail "LD17: even count: rc=$rc out: $out"
fi
if [ "$(row_of "$RN/even.tsv" scripts/x/test-fresh.sh)" = 70 ] && grepq "$out" -x 'ledger-drift: renew changed scripts/x/test-fresh.sh old=none new=70'; then
  pass "LD17: a suite with no row gets one"
else
  fail "LD17: no row added; out: $out"
fi
rn_logs "$RN/bounds" scripts/x/test-pct-only.sh 35 35 35
rn_logs "$RN/bounds" scripts/x/test-sec-only.sh 250 250 250
rn_logs "$RN/bounds" scripts/x/test-low.sh 74 74 74
rn_logs "$RN/bounds" scripts/x/test-steady.sh 149 149 149
out=$(renew "$RN/bounds.tsv" "$RN/bounds" "$FXR/ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/bounds.tsv" scripts/x/test-pct-only.sh)" = 20 ]; then
  pass "LD17: 75% off but 15 s keeps the row"
else
  fail "LD17: percent only: rc=$rc out: $out"
fi
if [ "$(row_of "$RN/bounds.tsv" scripts/x/test-sec-only.sh)" = 200 ]; then
  pass "LD17: 50 s off but exactly 25% keeps the row"
else
  fail "LD17: seconds only: out: $out"
fi
if [ "$(row_of "$RN/bounds.tsv" scripts/x/test-low.sh)" = 74 ] && [ "$(row_of "$RN/bounds.tsv" scripts/x/test-steady.sh)" = 149 ]; then
  pass "LD17: past both bounds downwards changes the row"
else
  fail "LD17: downwards: out: $out"
fi
printf 'scripts/x/test-half.sh\t62\n' > "$RN/half-ledger.tsv"
rn_logs "$RN/half" scripts/x/test-half.sh 77 77 78 78
out=$(renew "$RN/half.tsv" "$RN/half" "$RN/half-ledger.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/half.tsv" scripts/x/test-half.sh)" = 62 ]; then
  pass "LD17: a median exactly 25% off keeps the row before rounding (77.5 against 62)"
else
  fail "LD17: half second at the bound: rc=$rc out: $out"
fi

awk '/^cat .*FIXEOF.$/ { f = 1; next } f && /^FIXEOF$/ { exit } f' "$RST_FIXTURE_DIR/test-run-shell-tests-ledger-fresh.sh" > "$RN/table.tsv"
[ "$(rows_in "$RN/table.tsv")" -gt 100 ] || fail "LD18: the Case 22w table was not read"

echo "== LD18: the upper limits =="
rn_logs "$RN/cap" scripts/x/test-low.sh 1000 1000 1000
rn_logs "$RN/cap" "$LD7_PANEL_SUITE" 1500 1500 1500
{ mkdir -p "$RN/limits/ci" && ln -s "$SRC_ROOT/scripts/lib" "$RN/limits/lib" && cp "$LD" "$RST_FIXTURE_DIR/run-shell-tests.sh" "$RST_FIXTURE_DIR/parallel-deny.txt" "$RN/limits/ci/" &&
  awk -F'\t' -v k="$LD7_PANEL_SUITE" '$1 != k' "$RST_FIXTURE_DIR/test-run-shell-tests-ledger-fresh.sh" > "$RN/limits/ci/test-run-shell-tests-ledger-fresh.sh"; } || fail "LD18: cannot make the copy without the panel's row"
names_of "$RN/table.tsv" "$RN/cap"/*.log > "$RN/tracked"
out=$(bash "$RN/limits/ci/ledger-drift.sh" --tracked "$RN/tracked" --renew "$RN/cap.tsv" --logs "$RN/cap" --ledger "$RN/table.tsv" 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/cap.tsv" scripts/x/test-low.sh)" = "$LD7_CEILING" ] \
   && [ "$(row_of "$RN/cap.tsv" "$LD7_PANEL_SUITE")" = "$LD7_PANEL_CEILING" ] \
   && grepq "$out" -x "ledger-drift: renew above-limit scripts/x/test-low.sh median=1000 limit=900 row=900" \
   && grepq "$out" -x "ledger-drift: renew above-limit $LD7_PANEL_SUITE median=1500 limit=1350 row=1350"; then
  pass "LD18: medians above the limits are written as 900 and 1350, with the real seconds named"
else
  fail "LD18: rc=$rc out: $out"
fi

echo "== LD19: the Case 22w table keeps its rows when the new list would break its bound =="
ld19_suite=$(awk -F'\t' '$2 + 0 > most { most = $2 + 0; suite = $1 } END { print suite }' "$RN/table.tsv")
rn_logs "$RN/w" "$ld19_suite" 10 10 10
rn_logs "$RN/w" scripts/x/test-low.sh 300 300 300
out=$(renew "$RN/w.tsv" "$RN/w" "$RN/table.tsv"); rc=$?
if [ "$rc" -eq 0 ] && [ "$(row_of "$RN/w.tsv" "$ld19_suite")" = "$(row_of "$RN/table.tsv" "$ld19_suite")" ] \
   && [ "$(row_of "$RN/w.tsv" scripts/x/test-low.sh)" = 300 ] \
   && grepq "$out" -x "ledger-drift: renew kept-case22w $ld19_suite row=$(row_of "$RN/table.tsv" "$ld19_suite") median=10"; then
  pass "LD19: the table suite keeps its row and is named with both numbers; a suite outside the table still changes"
else
  fail "LD19: rc=$rc out: $out"
fi

echo "== LD20: the list goes only into a new file =="
cp "$FXR/ledger.tsv" "$RN/input.tsv" || fail "LD20: cannot copy the input ledger"
out=$(renew "$RN/input.tsv" "$FXR" "$RN/input.tsv"); rc_in=$?
mkdir -p "$RN/copy/ci" || fail "LD20: cannot make the copy directory"
cp "$LD" "$RN/copy/ci/ledger-drift.sh" || fail "LD20: cannot copy the script"
cp "$FXR/ledger.tsv" "$RN/copy/ci/suite-durations.tsv" || fail "LD20: cannot copy the ledger"
out_repo=$(bash "$RN/copy/ci/ledger-drift.sh" --renew "$RN/copy/ci/suite-durations.tsv" --logs "$FXR" --ledger "$FXR/ledger.tsv" 2>&1); rc_repo=$?
if [ "$rc_in" -eq 2 ] && cmp -s "$RN/input.tsv" "$FXR/ledger.tsv" && [ "$rc_repo" -eq 2 ] && cmp -s "$RN/copy/ci/suite-durations.tsv" "$FXR/ledger.tsv" \
   && grepq "$out" -F 'never written over' && grepq "$out_repo" -F 'never written over'; then
  pass "LD20: --renew refuses its input ledger and the repository's ledger"
else
  fail "LD20: input rc=$rc_in repo rc=$rc_repo out: $out / $out_repo"
fi

echo "== LD21: a pull request run from a branch called main is not read =="
mkdir -p "$RN/ghbin" || fail "LD21: cannot make the stub directory"
cat >"$RN/ghbin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$2" = list ]; then
  while [ $# -gt 1 ] && [ "$1" != --jq ]; do [ "$1" != --limit ] || limit=$2; shift; done
  printf '%s' '[{"databaseId":222,"event":"pull_request","headBranch":"main"},{"databaseId":444,"event":"workflow_dispatch","headBranch":"fix/x"},{"databaseId":111,"event":"merge_group","headBranch":"gh-readonly-queue/main/pr-1-a"},{"databaseId":333,"event":"push","headBranch":"main"}]' | jq ".[:$limit]" | jq -r "$2"
  exit
fi
id=${2#*/actions/runs/}
echo "${id%%/*}" >>"$GH_VIEWED"
STUB
chmod +x "$RN/ghbin/gh"
: >"$RN/viewed"
out=$(env -u GITHUB_REPOSITORY PATH="$RN/ghbin:$PATH" GH_VIEWED="$RN/viewed" bash "$LD" --runs 1 --renew "$RN/gh.tsv" --ledger "$FXR/ledger.tsv" 2>&1)
if [ "$(tr '\n' ' ' <"$RN/viewed")" = "111 " ]; then
  pass "LD21: a newer pull request run takes no place from the runs asked for"
else
  fail "LD21: read '$(tr '\n' ' ' <"$RN/viewed")' out: $out"
fi

echo "== LD22: a ledger that cannot be read writes no list =="
mkdir -p "$RN/ledgerdir" || fail "LD22: cannot make the directory"
out=$(renew "$RN/unread.tsv" "$FXR" "$RN/ledgerdir"); rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$RN/unread.tsv" ] && grepq "$out" -F 'the ledger cannot be read'; then
  pass "LD22: rc 2, no list"
else
  fail "LD22: rc=$rc out: $out"
fi

echo "== LD23: fewer runs than asked writes no list =="
: >"$RN/viewed"
out=$(env -u GITHUB_REPOSITORY PATH="$RN/ghbin:$PATH" GH_VIEWED="$RN/viewed" bash "$LD" --runs 3 --renew "$RN/few.tsv" --ledger "$FXR/ledger.tsv" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && [ ! -s "$RN/viewed" ] && [ ! -e "$RN/few.tsv" ] && grepq "$out" -F 'fewer than 3 green main runs'; then
  pass "LD23: two runs where three were asked: rc 2, no list"
else
  fail "LD23: rc=$rc out: $out"
fi
: >"$RN/viewed"
out=$(env -u GITHUB_REPOSITORY PATH="$RN/ghbin:$PATH" GH_VIEWED="$RN/viewed" bash "$LD" --runs 2 --renew "$RN/two.tsv" --ledger "$FXR/ledger.tsv" 2>&1)
if [ "$(tr '\n' ' ' <"$RN/viewed")" = "111 333 " ]; then
  pass "LD23: two runs where two were asked: both are read"
else
  fail "LD23: read '$(tr '\n' ' ' <"$RN/viewed")' out: $out"
fi
: >"$RN/viewed"
out=$(env -u GITHUB_REPOSITORY PATH="$RN/ghbin:$PATH" GH_VIEWED="$RN/viewed" bash "$LD" --runs 3 --ledger "$FXR/ledger.tsv" 2>&1)
if [ "$(tr '\n' ' ' <"$RN/viewed")" = "111 333 " ]; then
  pass "LD23: the drift check reads the runs there are"
else
  fail "LD23: drift check read '$(tr '\n' ' ' <"$RN/viewed")' out: $out"
fi

echo "== LD24: a run too large for a whole-run log is read by shard =="
cat >"$RN/ghbin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "run list "*)
    while [ "$1" != --jq ]; do shift; done
    echo '[{"databaseId":111,"event":"push","headBranch":"main"}]' | jq -r "$2" ;;
  "api repos/$GH_WANT_REPO/actions/runs/111/jobs?per_page=30 --paginate --jq "*)
    jq -r --arg only "$GH_ONLY" "{jobs: [.jobs[] | select(.name | startswith(\$only))]} | $5" <<'JOBS'
{"jobs":[
  {"id":101,"name":"shell-unit-shard (ubuntu-latest, 1)","conclusion":"success"},
  {"id":102,"name":"shell-unit-shard (ubuntu-latest, 2)","conclusion":"success"},
  {"id":103,"name":"lint","conclusion":"success"},
  {"id":104,"name":"shell-unit-shard (ubuntu-latest, 3)","conclusion":"skipped"},
  {"id":105,"name":"shell-unit-shard (ubuntu-latest, 4)","conclusion":"cancelled","steps":[]}
]}
JOBS
    ;;
  "run view --job 101 --log$GH_WANT_FLAG")
    [ "$GH_MISSING" != 101 ] || exit 1
    printf 'shell-unit-shard (ubuntu-latest, 1)\trun\t2026-01-01T00:00:00Z [PASS] scripts/x/test-low.sh (100s)\n' ;;
  "run view --job 102 --log$GH_WANT_FLAG")
    touch "$GH_SECOND"
    printf 'shell-unit-shard (ubuntu-latest, 2)\trun\t2026-01-01T00:00:00Z [PASS] scripts/x/test-steady.sh (200s)\n' ;;
  *) echo "HTTP 502: $*" >&2; exit 1 ;;
esac
STUB
fetch_shards() {
  local want='{owner}/{repo}'
  [ -z "${3:-}" ] || want=$3
  env -u GITHUB_REPOSITORY PATH="$RN/ghbin:$PATH" GH_MISSING="$1" GH_SECOND="$RN/second-$1" GH_ONLY="${2:-}" \
    GH_WANT_REPO="$want" GH_WANT_FLAG="${3:+ -R $3}" ${3:+GITHUB_REPOSITORY="$3"} \
    bash "$LD" --runs 1 --ledger "$FXR/ledger.tsv" --tracked "$NR/tracked" 2>&1
}
out=$(fetch_shards none); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'logs=1 suites=2 shards=2' && grepq "$out" -F 'ledger-drift: OK'; then
  pass "LD24: both shards contribute to one balanced run"
else
  fail "LD24: expected both shard logs in one run; rc=$rc out: $out"
fi
out=$(fetch_shards none '' acme/repo); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -F 'logs=1 suites=2 shards=2'; then
  pass "LD24: GITHUB_REPOSITORY names the repository in the job list and in each log read"
else
  fail "LD24: expected acme/repo in every read; rc=$rc out: $out"
fi

echo "== LD25: a missing shard is named and does not hide the next shard =="
out=$(fetch_shards 101); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F 'no log for job shell-unit-shard (ubuntu-latest, 1)' \
   && [ -f "$RN/second-101" ] && ! grepq "$out" -F 'ledger-drift: OK'; then
  pass "LD25: missing first shard reported, second read, no clean verdict"
else
  fail "LD25: expected a named missing shard, second log read and rc 2; rc=$rc out: $out"
fi

echo "== LD26: a run with no job of the asked name is not read as an empty log =="
out=$(fetch_shards none lint); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -F 'no listed job name starts with' && ! grepq "$out" -F 'ledger-drift: OK'; then
  pass "LD26: no matching job is named and gives no verdict"
else
  fail "LD26: expected rc 2 and the unmatched prefix named; rc=$rc out: $out"
fi

echo "== LD27: a job log that cannot be written fails the read =="
out=$(env PATH="$RN/ghbin:$PATH" GH_MISSING=none GH_SECOND="$RN/second-write" GH_ONLY='' GH_WANT_REPO=acme/repo GH_WANT_FLAG=' -R acme/repo' \
  bash "$(dirname "$LD")/../lib/run-log.sh" 111 'shell-unit-shard (ubuntu-latest, ' acme/repo 2>&1 >&-); rc=$?
if [ "$rc" -eq 1 ] && grepq "$out" -F 'cannot write the log of job'; then
  pass "LD27: a failed write is named and returns 1"
else
  fail "LD27: expected rc 1 and the unwritten job named; rc=$rc out: $out"
fi

rst_tally
