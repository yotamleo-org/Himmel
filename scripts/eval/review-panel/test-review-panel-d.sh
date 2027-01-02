#!/usr/bin/env bash
# Promise: run.sh --jobs runs cases side by side, re-runs cap refusals, and leaves no process behind when it is stopped.
# selector: names run.sh score.py
# shellcheck disable=SC2034,SC2153,SC2154  # state and helpers are shared through the sourced lib
set -u
# shellcheck source=test_review_panel_lib.sh
. "$(cd "$(dirname "$0")" && pwd)/test_review_panel_lib.sh"
export CRITICS_LOCAL_JSON="$TMP/no-overlay.json"
unset CRITICS_JSON CRITICS_BASE_JSON CRITIC_PARALLEL STUB_PAR_LOG

JD="$TMP/jobs"; mkdir -p "$JD"; stub_launcher "$JD"
cat > "$JD/stub.sh" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
d="$JOBS_DIR"; cid="$(basename "$(pwd)")"
echo "$cid" >> "$d/order"
if [ -e "$d/dirty-check" ] && [ ! -e "$d/calls-$cid" ]; then
  for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop .admit-lock; do
    [ ! -e "$JOBS_OUT/$f" ] || echo "$cid $f" >> "$d/dirty-seen"
  done
fi
echo x >> "$d/calls-$cid"
n="$(wc -l < "$d/calls-$cid" | tr -d ' ')"
count() { ls "$d/inflight" 2>/dev/null | wc -l | tr -d ' '; }
if [ -e "$d/barrier" ]; then
  mkdir -p "$d/inflight"; echo "$$" > "$d/inflight/$$"
  c="$(count)"; echo "$c" >> "$d/counts"; i=0
  while [ "$c" -lt 3 ] && [ ! -e "$d/released" ] && [ "$i" -lt 100 ]; do
    sleep 0.1; i=$((i + 1)); c="$(count)"; echo "$c" >> "$d/counts"
  done
  if [ "$c" -ge 3 ]; then : > "$d/released"; elif [ ! -e "$d/released" ]; then : > "$d/released"; : > "$d/timed-out"; fi
  sleep 2
  count >> "$d/counts"
  rm -f "$d/inflight/$$"
fi
[ ! -f "$d/delay-$cid" ] || sleep "$(cat "$d/delay-$cid")"
if [ -e "$d/hold-$cid" ]; then
  : > "$d/waiting-$cid-$n"; i=0
  while [ ! -e "$d/go-$cid-$n" ] && [ "$i" -lt 400 ]; do sleep 0.1; i=$((i + 1)); done
fi
[ ! -e "$d/stop-first" ] || [ "$n" -gt 1 ] || : > "$JOBS_OUT/.admit-stop"
if [ -e "$d/hang" ]; then
  timeout 60 sleep 60 & tp=$!  # gnu-ok: the stub reproduces the critics' own timeout process group
  sp=""; i=0
  while [ -z "$sp" ] && [ "$i" -lt 100 ]; do sp="$(pgrep -P "$tp" | head -1)"; [ -n "$sp" ] || sleep 0.1; i=$((i + 1)); done
  echo "$sp" > "$d/sleep-$cid"
  wait "$tp"
fi
if [ -e "$d/stubborn" ]; then
  bash -c 'trap "" TERM; echo $$ > "$1"; while :; do sleep 1; done' _ "$d/stubborn-$cid" &
  wait
fi
want=0; [ ! -f "$d/refuse-$cid" ] || want="$(cat "$d/refuse-$cid")"
[ ! -f "$d/refuse-all" ] || want="$(cat "$d/refuse-all")"
resp=2
if [ "$n" -le "$want" ]; then
  echo 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op' >&2
  resp=$((resp - 1))
else
  echo 'panel-availability: claude ok responding-model(claude-opus-5-5)' >&2
fi
if [ -f "$d/http-$cid" ]; then
  echo 'panel-availability: codex unavailable (rc=1) reason=http-4xx' >&2; resp=$((resp - 1))
else
  echo 'panel-availability: codex ok responding-model(gpt-6.2-sol)' >&2
fi
[ ! -e "$d/mark-launches" ] || echo "$n" > "$CRITIC_LAUNCH_RECEIPTS/mark"
[ ! -f "$d/exit-$cid" ] || exit "$(cat "$d/exit-$cid")"
printf '# Critic Panel Review (%s/2 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$resp"
EOF
jstate() { local n="$1"; shift; mkdir -p "$JD/$n"; local f; for f in "$@"; do : > "$JD/$n/$f"; done; }
jfile() { mkdir -p "$JD/$1"; printf '%s\n' "$3" > "$JD/$1/$2"; }
jrun() {
  local n="$1"; shift
  mkdir -p "$JD/$n"
  JOBS_DIR="$JD/$n" JOBS_OUT="$JD/$n-out" REVIEW_PANEL_CMD="$JD/stub.sh" REVIEW_PANEL_SCRATCH="$JD/$n-scratch" \
    REVIEW_PANEL_ADMIT_BACKOFF_SECS="${JB-0}" \
    bash "$RUN" --out "$JD/$n-out" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex,claude --allow-claude-api "$@" >"$JD/$n.log" 2>&1
}
peak() { sort -n "$JD/$1/counts" 2>/dev/null | tail -1; }
nfiles() { local n=0 f; for f in "$@"; do [ ! -e "$f" ] || n=$((n + 1)); done; echo "$n"; }
ONLY5="case-01,case-02,case-03,case-04,case-05"
ONLY3="case-01,case-02,case-03"
jstate t1 barrier; jrun t1 --only "$ONLY5" --jobs 3; rc=$?
eq "jobs T1: --jobs 3 over 5 cases exits 0, peak exactly 3, the barrier never timed out" \
  "$rc:$(peak t1):$([ -e "$JD/t1/timed-out" ] && echo timed-out || echo ok)" "0:3:ok"
jstate t1b barrier released; jrun t1b --only "$ONLY3" --jobs 1; rc=$?
eq "jobs T1b: --jobs 1 keeps one case in flight" "$rc:$(peak t1b)" "0:1"
for bad in '' 0 5 x -1 02; do
  jstate t3; rm -f "$JD/t3/order"; jrun t3 --only case-01 --jobs "$bad"; rc=$?
  eq "jobs T3: --jobs '$bad' exits 2 with the K message and no panel call" \
    "$rc:$(grep -c -e '--jobs needs an integer from 1 to 4' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
done
jstate t3; jrun t3 --only case-01 --jobs; rc=$?
eq "jobs T3: --jobs with no value exits 2 and makes no panel call" "$rc:$(grep -c -e '--jobs needs' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
for badb in x 301 -1 1.5; do
  jstate t3; rm -f "$JD/t3/order"; JB="$badb" jrun t3 --only case-01 --jobs 2; rc=$?
  eq "jobs T3: a back-off of '$badb' under --jobs exits 2 with the B message and no panel call" \
    "$rc:$(grep -c -e 'REVIEW_PANEL_ADMIT_BACKOFF_SECS needs an integer from 0 to 300' "$JD/t3.log"):$([ -e "$JD/t3/order" ] && echo called || echo none)" "2:1:none"
done
jstate t2 barrier released; mkdir -p "$JD/t2-out"; printf 'stale\n' > "$JD/t2-out/admission-reruns.log"
REVIEW_PANEL_JOBS=3 jrun t2 --only "$ONLY3"; rc=$?
eq "jobs T2: no --jobs: exit 0, peak 1, the cases ran in case order" "$rc:$(peak t2):$(tr '\n' ' ' < "$JD/t2/order")" "0:1:case-01 case-02 case-03 "
eq "jobs T2: no --jobs: a stale admission-reruns.log is gone from the bundle" "$([ -e "$JD/t2-out/admission-reruns.log" ] && echo present || echo gone)" "gone"
eq "jobs T2: no --jobs: neither REVIEW_PANEL_* name is recorded as an override" "$(mget "$JD/t2-out" protocol/overrides)" '{"CRITIC_PARALLEL": "1"}'
jstate t4; jfile t4 delay-case-01 3; jfile t4 delay-case-02 1; jfile t4 delay-case-03 2; jfile t4 delay-case-04 1; jfile t4 exit-case-04 1
jrun t4 --only "$ONLY5" --jobs 3; rc=$?
eq "jobs T4: --jobs 3 exits 0 and every case has its .md, .err and .rc" \
  "$rc:$(nfiles "$JD"/t4-out/case-0[1-5].md "$JD"/t4-out/case-0[1-5].err "$JD"/t4-out/case-0[1-5].rc)" "0:15"
eq "jobs T4: the slowest case is scored as performed, the failing one is the only unscored" "$(jget "$JD/t4-out/scores.json" unscored)" '["case-04"]'
eq "jobs T4: every .rc is no newer than scores.json" \
  "$(python3 -c 'import os,sys; d=sys.argv[1]; s=os.stat(d+"/scores.json").st_mtime_ns; print(all(os.stat(d+"/case-0%d.rc" % i).st_mtime_ns <= s for i in range(1, 6)))' "$JD/t4-out")" "True"
jstate t4b dirty-check; mkdir -p "$JD/t4b-out/.admit-lock"
for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop; do printf 'stale\n' > "$JD/t4b-out/$f"; done
jrun t4b --only "$ONLY3" --jobs 2; rc=$?
eq "jobs T4b: a dirty out dir: no stub call saw an old admit file, and none is left" \
  "$rc:$([ -e "$JD/t4b/dirty-seen" ] && echo seen || echo clean):$(nfiles "$JD"/t4b-out/admission-reruns.log "$JD"/t4b-out/.admit-*)" "0:clean:0"
calls() { wc -l < "$JD/$1/calls-$2" 2>/dev/null | tr -d ' '; }
rlog() { cat "$JD/$1-out/admission-reruns.log" 2>/dev/null; }
jstate t4c dirty-check; jfile t4c refuse-case-01 1; mkdir -p "$JD/t4c-out/.admit-lock"
for f in admission-reruns.log .admit-final-streak .admit-breaker .admit-stop; do printf 'stale\n' > "$JD/t4c-out/$f"; done
jrun t4c --only case-01 --jobs 2; rc=$?
eq "jobs T4b: a dirty out dir still re-runs a refused case, once, and logs it" \
  "$rc:$(calls t4c case-01):$(rlog t4c | wc -l | tr -d ' '):$([ -e "$JD/t4c/dirty-seen" ] && echo seen || echo clean)" "0:2:1:clean"
jstate t5; jfile t5 refuse-case-01 1; jstate t5 http-case-02
jrun t5 --only case-01,case-02 --jobs 2; rc=$?
eq "jobs T5: the refused case ran twice and its final .err has no refusal, the http case ran once" \
  "$rc:$(calls t5 case-01):$(calls t5 case-02):$(grep -c SKIPPED-FLEET "$JD/t5-out/case-01.err")" "0:2:1:0"
jstate tl mark-launches; jfile tl refuse-case-01 1
jrun tl --only case-01 --jobs 1; rc=$?
eq "request: a second panel call for a refused case writes into directory 2 and directory 1 keeps its files" \
  "$rc:$(cat "$JD/tl-out/case-01.launches/1/mark" 2>/dev/null):$(cat "$JD/tl-out/case-01.launches/2/mark" 2>/dev/null):$([ -e "$JD/tl-out/case-01.launches/3" ] && echo extra || echo none)" "0:1:2:none"
eq "jobs T5: the log holds one line, in the D2 shape" \
  "$(rlog t5 | wc -l | tr -d ' '):$(rlog t5 | grep -c -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z case-01 attempt 1 refused-at-cap claude$')" "1:1"
jstate t7; jfile t7 refuse-case-01 99
jrun t7 --only case-01,case-02,case-03 --jobs 1; rc=$?
eq "jobs T7: a case refused every time ran 3 times, the run exits 0, the log ends with final" \
  "$rc:$(calls t7 case-01):$(rlog t7 | tail -1 | grep -c -E 'case-01 attempt 3 refused-at-cap claude final$'):$(cat "$JD/t7-out/case-01.rc")" "0:3:1:0"
eq "jobs T7: one final does not trip the breaker, and an unrefused case after it empties the streak" \
  "$([ -e "$JD/t7-out/.admit-breaker" ] && echo latched || echo open):$(wc -c < "$JD/t7-out/.admit-final-streak" | tr -d ' ')" "open:0"
jstate t8; jfile t8 refuse-all 99
jrun t8 --only "$ONLY5" --jobs 1; rc=$?
eq "jobs T8: every case refused, --jobs 1: the first 3 cases ran 3 times, the rest once" \
  "$rc:$(calls t8 case-01)$(calls t8 case-02)$(calls t8 case-03)$(calls t8 case-04)$(calls t8 case-05)" "0:33311"
eq "jobs T8: one breaker line, and the latch file" "$(rlog t8 | grep -c ' breaker: '):$([ -e "$JD/t8-out/.admit-breaker" ] && echo latched)" "1:latched"
jstate t8a; jfile t8a refuse-all 99
for c in 1 2 3 4 5 6; do jfile t8a delay-case-0"$c" 1; done
jrun t8a --only case-01,case-02,case-03,case-04,case-05,case-06 --jobs 2; rc=$?
tot=0; for c in 1 2 3 4 5 6; do tot=$((tot + $(calls t8a case-0"$c"))); done
eq "jobs T8b: --jobs 2, 6 cases all refused: at most (3 + K - 1) x 2 = 8 extra calls, one breaker line" \
  "$rc:$([ $((tot - 6)) -le 8 ] && echo bounded):$(rlog t8a | grep -c ' breaker: ')" "0:bounded:1"
eq "jobs T8b: after the breaker line only cases that already passed their check log anything" \
  "$(python3 -c 'import sys
L = open(sys.argv[1]).read().splitlines()
cid = lambda l: l.split()[0] if " breaker: " in l or " lock busy" in l else l.split()[1]
b = [i for i, l in enumerate(L) if " breaker: " in l][0]
print({cid(l) for l in L[b + 1:]} <= {cid(l) for l in L[:b]})' "$JD/t8a-out/admission-reruns.log")" "True"
jdrive() {
  local n="$1" ev i; shift
  for ev in "$@"; do
    i=0; while [ ! -e "$JD/$n/waiting-${ev%%:*}-${ev##*:}" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
    : > "$JD/$n/go-${ev%%:*}-${ev##*:}"
  done
}
jstate t8b
for c in 1 2 3 4 5 6 7; do jstate t8b hold-case-0"$c"; done
for c in 1 3 4 5 7; do jfile t8b refuse-case-0"$c" 99; done
jrun t8b --only case-01,case-02,case-03,case-04,case-05,case-06,case-07 --jobs 2 & jp=$!
t8b_log="$JD/t8b-out/admission-reruns.log"; t8b_streak="$JD/t8b-out/.admit-final-streak"
jwaitlog() { local i=0; while ! grep -q -e "$1" "$t8b_log" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done; }
jwaitempty() { local i=0; while { [ ! -e "$t8b_streak" ] || [ -s "$t8b_streak" ]; } && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done; }
jdrive t8b case-01:1 case-01:2 case-01:3
jwaitlog "case-01 attempt 3"
jdrive t8b case-02:1
jwaitempty
jdrive t8b case-03:1 case-03:2 case-03:3
jwaitlog "case-03 attempt 3"
jdrive t8b case-04:1 case-04:2 case-04:3
jwaitlog "case-04 attempt 3"
jdrive t8b case-05:1 case-05:2 case-05:3
jwaitlog " breaker: "
jdrive t8b case-06:1
jwaitempty
jdrive t8b case-07:1
wait "$jp"; rc=$?
eq "jobs T8b: interleaved: an unrefused case resets the streak, the third final in a row latches, a later unrefused case never un-latches" \
  "$rc:$(for c in 1 2 3 4 5 6 7; do printf '%s' "$(calls t8b case-0"$c")"; done):$(rlog t8b | grep -c ' breaker: '):$([ -e "$JD/t8b-out/.admit-breaker" ] && echo latched):$(wc -c < "$JD/t8b-out/.admit-final-streak" | tr -d ' ')" "0:3133311:1:latched:0"
jstate q4 stop-first; jfile q4 refuse-case-01 99
jrun q4 --only case-01 --jobs 1; rc=$?
eq "jobs Q4: a stop marker made during the first call ends the case: one call, no re-run logged" "$rc:$(calls q4 case-01):$(rlog q4 | wc -l | tr -d ' ')" "0:1:0"
jstate t4d hold-case-03
jrun t4d --only "$ONLY3" --jobs 3 & jp=$!
i=0; while [ ! -e "$JD/t4d/waiting-case-03-1" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
sleep 2
eq "jobs T4: while the last case is still running the scorer has not started" \
  "$(jget "$JD/t4d-out/swept.json" rechecked):$([ -e "$JD/t4d-out/scores.json" ] && echo scored || echo none)" "false:none"
: > "$JD/t4d/go-case-03-1"; wait "$jp"; rc=$?
eq "jobs T4: once the last case ends the scorer runs" "$rc:$(jget "$JD/t4d-out/swept.json" rechecked):$([ -e "$JD/t4d-out/scores.json" ] && echo scored)" "0:true:scored"
spawner "$JD/spawn.py"
jspawn() {
  local n="$1" pf="$2"; shift 2
  mkdir -p "$JD/$n"; rm -f "$pf" "$pf.rc"
  JOBS_DIR="$JD/$n" JOBS_OUT="$JD/$n-out" REVIEW_PANEL_CMD="$JD/stub.sh" REVIEW_PANEL_SCRATCH="$JD/$n-scratch" REVIEW_PANEL_ADMIT_BACKOFF_SECS=0 \
    python3 -I "$JD/spawn.py" "$pf" bash "$RUN" --out "$JD/$n-out" --fixtures "$FIX" --key "$KEY" --no-ledger --critics codex,claude --allow-claude-api "$@" >"$JD/$n.log" 2>&1 &
}
for sig in TERM INT; do
  n9="t9-$sig"; jstate "$n9" hang
  jspawn "$n9" "$JD/$n9.pid" --only case-01,case-02 --jobs 2
  waitfile "$JD/$n9/sleep-case-01"; waitfile "$JD/$n9/sleep-case-02"; waitfile "$JD/$n9.pid"
  kill -"$sig" "$(cat "$JD/$n9.pid")"
  waitfile "$JD/$n9.pid.rc" 300
  want=143; [ "$sig" = INT ] && want=130
  eq "jobs T9: $sig to run.sh leaves no critic sleep alive and exits $want" \
    "$(cat "$JD/$n9.pid.rc" 2>/dev/null):$(gone "$(cat "$JD/$n9/sleep-case-01")" "$(cat "$JD/$n9/sleep-case-02")" && echo gone || echo alive)" "$want:gone"
done
jstate t9c stubborn
jspawn t9c "$JD/t9c.pid" --only case-01,case-02 --jobs 2
waitfile "$JD/t9c/stubborn-case-01"; waitfile "$JD/t9c/stubborn-case-02"; waitfile "$JD/t9c.pid"
kill -TERM "$(cat "$JD/t9c.pid")"
waitfile "$JD/t9c.pid.rc" 400
eq "jobs T9c: a child that ignores TERM under a parent that dies is killed too" \
  "$(cat "$JD/t9c.pid.rc" 2>/dev/null):$(gone "$(cat "$JD/t9c/stubborn-case-01")" "$(cat "$JD/t9c/stubborn-case-02")" && echo gone || echo alive)" "143:gone"
for f in "$JD"/t9c/stubborn-case-0?; do [ ! -s "$f" ] || kill -KILL "$(cat "$f")" 2>/dev/null; done
mkdir -p "$JD/t6"
SKIP_LINE='panel-availability: claude unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op'
printf 'run.sh: case-01\n%s\npanel-availability: codex ok responding-model(gpt-6.2-sol)\n' "$SKIP_LINE" > "$JD/t6/refused.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=10) reason=generic-rc-10: fleet-runtime: fleet-paused: the fleet is paused' > "$JD/t6/paused.err"
printf '%s\n' 'panel-availability: claude unavailable (timeout 240s) reason=timeout' > "$JD/t6/timeout.err"
printf '%s\n' 'panel-availability: codex unavailable (rc=5) reason=critic-skipped: critic-first-pass.sh: codex critic SKIPPED (api bank gate said SKIPPED-BANK: the bank is low) — clean no-op' > "$JD/t6/codex-skip.err"
printf '%s\n' 'critic-first-pass.sh: claude critic SKIPPED (api bank gate said SKIPPED-FLEET: the api lane is at its own admission limit) — clean no-op' > "$JD/t6/other-line.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=timeout: api bank gate said SKIPPED-FLEET' > "$JD/t6/wrong-reason.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped-x: api bank gate said SKIPPED-FLEET' > "$JD/t6/near-reason.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api bank gate said SKIPPED-FLEETS' > "$JD/t6/near-detail.err"
printf '%s\n' 'panel-availability: claude unavailable (rc=5) reason=critic-skipped: api bank gate said SKIPPED-BANK' > "$JD/t6/bank.err"
printf '\377\376 not utf-8\n' > "$JD/t6/binary.err"
: > "$JD/t6/empty.err"
capref() { python3 "$SCORE" cap-refused "$1" 2>/dev/null; echo "rc=$?"; }
eq "jobs T6: the 11-27 SKIPPED-FLEET line exits 0 and names the slug" "$(capref "$JD/t6/refused.err" | tr '\n' ' ')" "claude rc=0 "
for n in paused timeout codex-skip other-line wrong-reason near-reason near-detail bank binary empty; do
  eq "jobs T6: $n is not a cap refusal, exit 1 and no slug" "$(capref "$JD/t6/$n.err" | tr '\n' ' ')" "rc=1 "
done
eq "jobs T6: a missing file exits 2" "$(capref "$JD/t6/no-such.err" | tr '\n' ' ')" "rc=2 "
eq "jobs T6: a directory exits 2" "$(capref "$JD/t6" | tr '\n' ' ')" "rc=2 "
if [ "$(id -u)" != 0 ]; then
  cp "$JD/t6/refused.err" "$JD/t6/unreadable.err"; chmod 000 "$JD/t6/unreadable.err"
  eq "jobs T6: an unreadable file exits 2" "$(capref "$JD/t6/unreadable.err" | tr '\n' ' ')" "rc=2 "
  chmod 600 "$JD/t6/unreadable.err"
fi

echo
echo "test-review-panel-d: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
