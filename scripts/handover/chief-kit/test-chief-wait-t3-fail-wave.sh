#!/usr/bin/env bash
set -u
KP=HIMMEL
[ "$(uname -s)" = Linux ] || { echo "SKIP: chief-wait.sh is Linux-only"; exit 0; }
HERE="$(cd "$(dirname "$0")" && pwd)"
WAIT="${CHIEF_WAIT:-$HERE/chief-wait.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d -t chief-wait-t3-fail-wave.XXXXXX)" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

STUB="$WORK/stub"
mkdir -p "$STUB"
export STUB
cat > "$STUB/tick.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/tick.line"
EOF
cat > "$STUB/bank.sh" <<'EOF'
#!/usr/bin/env bash
cat "$STUB/bank"
EOF
cat > "$STUB/no-op.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$STUB/tf.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB/tf.calls"
[ -z "${T3F_STUB_DELAY:-}" ] || sleep "$T3F_STUB_DELAY"
[ ! -f "$STUB/tf.out" ] || cat "$STUB/tf.out"
exit "$(cat "$STUB/tf.rc" 2>/dev/null || echo 0)"
EOF
export CHIEF_WAIT_TICK="$STUB/tick.sh" CHIEF_WAIT_USAGE="$STUB/bank.sh"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000
export CHIEF_WAIT_DISPATCH="$STUB/no-dispatch.sh" CHIEF_WAIT_BUDGET="$STUB/no-op.sh"
export WAIT_SWEEP_CMD="$STUB/no-op.sh" WAIT_FOCUS_CMD="$STUB/no-op.sh"
export CHIEF_WAIT_PAGE_CMD="$STUB/no-op.sh" CHIEF_WAIT_PAGE_TIMEOUT=2
export HIMMEL_DENIAL_ACK_DIR="$WORK/acks" HIMMEL_CONFIG_DIR="$WORK/no-conf"
export HIMMEL_TEST_FIXTURE=1 CHIEF_WAIT_NOW_FILE="$STUB/now"
export CHIEF_WAIT_T3_FAIL="$STUB/tf.sh" CHIEF_WAIT_T3_FAIL_TIMEOUT=2
export CHIEF_WAIT_T3_FAIL_WAVE_SEC=20 CHIEF_WAIT_T3_FAIL_WAVE_MAX_SEC=120 CHIEF_WAIT_T3_REPEAT_SUPPRESS_SEC=3600
unset HIMMEL_FLAG_AUTO_GO HIMMEL_T3_FAIL_WAVE_OFF

printf 'TICK 03:00 hb=1m workers=N1:LIVE livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:LIVE inbox=none tick=UNKNOWN fleet=3/15 capacity=ok gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\n' > "$STUB/tick.line"
printf 'PROCEED\n' > "$STUB/bank"
printf 'auto_go\toff\tfeature\tA-1\tA-2\t2099-01-01\tfixture\n' > "$WORK/flags.tsv"; export HIMMEL_FLAGS_TSV="$WORK/flags.tsv"

T0=1000000
set_now() { printf '%s\n' "$1" > "$STUB/now.new" && mv -f "$STUB/now.new" "$STUB/now"; }
wait_exit() {
    local n=0
    while [ "$n" -lt 150 ]; do
        if ! kill -0 "$1" 2>/dev/null; then wait "$1"; rc=$?; return; fi
        sleep 0.1; n=$((n + 1))
    done
    rc=running
}
wait_cond() {
    local n=0
    while [ "$n" -lt 100 ]; do
        "$@" && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
start() {
    local inbox="$1" out="$2"; shift 2
    bash "$WAIT" "$inbox" "$@" > "$out" 2>"$out.err" &
    WPID=$!
}
stop_waiter() {
    kill "$1" 2>/dev/null
    local n=0
    while kill -0 "$1" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    kill -KILL "$1" 2>/dev/null
    wait "$1" 2>/dev/null
}
plain() {
    mkdir -p "$WORK/$1/consoles"
    FD="$WORK/$1/chief.md"; printf '# chief\n\n## Results\n' > "$FD"
    I="$WORK/$1/consoles/c.md"; : > "$I"
}
reset_case() { rm -f "$STUB"/tf.out "$STUB"/tf.rc "$STUB"/tf.calls; set_now "$T0"; }
calls() { [ -f "$STUB/tf.calls" ] || { echo 0; return; }; wc -l < "$STUB/tf.calls" | tr -d '[:space:]'; }
have_state() { [ -s "$I.wait.t3fail.state" ]; }
have_calls() { [ "$(calls)" -ge "$1" ]; }
have_rep() { [ -s "$I.wait.t3fail.rep" ]; }
wakes() { grep '^WAKE ' "$1" | paste -sd'|' -; }
nwakes() { grep -c '^WAKE ' "$1" || true; }
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$KP-$1" "$2" "$3" "$4" "$5" "${6:--}"; }
still_running() { kill -0 "$1" 2>/dev/null && echo running || echo exited; }

reset_case
{ row 901 ta run:ta:1 rate_limit 429; row 902 tb run:tb:1 provider_error 503; row 903 tc run:tc:1 rate_limit 429; } > "$STUB/tf.out"
plain s1
start "$I" "$WORK/s1.out" --doc "$FD"
wait_cond have_state || fail "(S1) the wave was never recorded"
check "(S1) three failures inside the wave window: no wake yet" "running" "$(still_running "$WPID")"
check "(S1) the helper was called with --doc" "--doc $FD" "$(head -n 1 "$STUB/tf.calls")"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S1) the matured wave exits 0" "0" "$rc"
check "(S1) exactly one batch wake carries count, classes and threads" \
    "WAKE t3-failed-batch count=3 classes=rate_limit,provider_error threads=$KP-901@ta,$KP-902@tb,$KP-903@tc" "$(wakes "$WORK/s1.out")"
check "(S1) the tick line follows the wake" "1" "$(grep -c '^TICK ' "$WORK/s1.out")"
check "(S1) the exit reason is the t3-failed wake" "yes" "$(grep -q 'exit=wake-t3-failed' "$I.wait" && echo yes)"
check "(S1) the wave state is cleared" "" "$(ls "$I.wait.t3fail.state" 2>/dev/null)"
stop_waiter "$WPID"

reset_case
{ row 901 ta run:ta:1 rate_limit 429; row 902 tb run:tb:1 rate_limit 429; row 903 tc run:tc:1 rate_limit 429; } > "$STUB/tf.out"
plain s2
start "$I" "$WORK/s2a.out" --doc "$FD"
wait_cond have_state || fail "(S2) the wave was never recorded"
printf -- '- 19:22Z [telegram from=1 chat=2] hold on\n' >> "$I"
wait_exit "$WPID"
check "(S2) an unrelated urgent wake interrupts the waiter mid-wave" "0|WAKE telegram" "$rc|$(wakes "$WORK/s2a.out")"
check "(S2) the pending wave survives the exit" "3" "$(sed 1d "$I.wait.t3fail.state" | wc -l | tr -d '[:space:]')"
stop_waiter "$WPID"
set_now $((T0 + 25))
start "$I" "$WORK/s2b.out" --doc "$FD"
wait_exit "$WPID"
check "(S2) the re-armed waiter flushes the matured wave as one batch" \
    "0|WAKE t3-failed-batch count=3 classes=rate_limit threads=$KP-901@ta,$KP-902@tb,$KP-903@tc" "$rc|$(wakes "$WORK/s2b.out")"
stop_waiter "$WPID"
start "$I" "$WORK/s2c.out" --doc "$FD"
wait_cond have_calls 4 || fail "the helper did not run 4 times (line $LINENO)"
check "(S2) the storm woke exactly once across both exits" "0" "$(nwakes "$WORK/s2c.out")"
stop_waiter "$WPID"

reset_case
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s3
start "$I" "$WORK/s3.out" --doc "$FD"
wait_cond have_state || fail "(S3) the failure was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S3) a lone failure wakes as t3-failed with ids and enums only" \
    "WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429" "$(wakes "$WORK/s3.out")"
stop_waiter "$WPID"

reset_case
row 901 ta run:ta:1 usage_limit usage_cap 2026-12-05T12:00:00Z > "$STUB/tf.out"
plain s4
start "$I" "$WORK/s4.out" --doc "$FD"
wait_cond have_state || fail "(S4) the failure was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S4) a usage_limit wake names its reset time" \
    "WAKE t3-failed $KP-901 ta run=run:ta:1 class=usage_limit code=usage_cap reset=2026-12-05T12:00:00Z" "$(wakes "$WORK/s4.out")"
stop_waiter "$WPID"
set_now $((T0 + 5000))
start "$I" "$WORK/s4b.out" --doc "$FD"
wait_cond have_calls 4 || fail "the helper did not run 4 times (line $LINENO)"
check "(S4) the same stationary run never wakes again, even for usage_limit" "running|0" "$(still_running "$WPID")|$(nwakes "$WORK/s4b.out")"
check "(S4) the pair is recorded in the seen ledger once" "ta run:ta:1" "$(cat "$I.wait.t3fail.seen")"
stop_waiter "$WPID"

reset_case
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s5
export CHIEF_WAIT_T3_REPEAT_SUPPRESS_SEC=0
start "$I" "$WORK/s5.out" --doc "$FD"
wait_cond have_state || fail "(S5) the failure was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
stop_waiter "$WPID"
set_now $((T0 + 60))
start "$I" "$WORK/s5b.out" --doc "$FD"
wait_cond have_calls 3 || fail "the helper did not run 3 times (line $LINENO)"
check "(S5) with repeat suppression off a stationary run still wakes at most once" "running|0" "$(still_running "$WPID")|$(nwakes "$WORK/s5b.out")"
stop_waiter "$WPID"
export CHIEF_WAIT_T3_REPEAT_SUPPRESS_SEC=3600

reset_case
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s6
start "$I" "$WORK/s6a.out" --doc "$FD"
wait_cond have_state || fail "(S6) the first failure was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
stop_waiter "$WPID"
set_now $((T0 + 100))
row 901 ta run:ta:2 rate_limit 429 > "$STUB/tf.out"
start "$I" "$WORK/s6b.out" --doc "$FD"
wait_cond have_calls 3 || fail "the helper did not run 3 times (line $LINENO)"
wait_cond have_rep || fail "(S6) the suppressed repeat was never counted"
check "(S6) a new run, same thread and same class and code, wakes nothing" "running|0|none" "$(still_running "$WPID")|$(nwakes "$WORK/s6b.out")|$(ls "$I.wait.t3fail.state" 2>/dev/null || echo none)"
check "(S6) the suppressed repeat is counted" "1" "$(cat "$I.wait.t3fail.rep")"
stop_waiter "$WPID"
set_now $((T0 + 200))
{ row 901 ta run:ta:2 rate_limit 429; row 902 tb run:tb:1 provider_error 503; } > "$STUB/tf.out"
start "$I" "$WORK/s6c.out" --doc "$FD"
wait_cond have_state || fail "(S6) the distinct failure was never recorded"
set_now $((T0 + 225))
wait_exit "$WPID"
check "(S6) the next distinct wake reports repeats_suppressed" \
    "WAKE t3-failed $KP-902 tb run=run:tb:1 class=provider_error code=503 repeats_suppressed=1" "$(wakes "$WORK/s6c.out")"
check "(S6) the count resets after it is reported" "" "$(ls "$I.wait.t3fail.rep" 2>/dev/null)"
stop_waiter "$WPID"
set_now $((T0 + 4000))
row 901 ta run:ta:3 rate_limit 429 > "$STUB/tf.out"
start "$I" "$WORK/s6d.out" --doc "$FD"
wait_cond have_state || fail "(S6) the failure after the suppress window was never recorded"
set_now $((T0 + 4025))
wait_exit "$WPID"
check "(S6) past the suppress window the same key wakes again" \
    "WAKE t3-failed $KP-901 ta run=run:ta:3 class=rate_limit code=429" "$(wakes "$WORK/s6d.out")"
stop_waiter "$WPID"

reset_case
{ row 901 ta run:ta:1 runtime_request approval_pending; row 901 ta run:ta:2 usage_limit usage_cap -; row 901 ta run:ta:3 usage_limit usage_cap_b 2026-12-05T12:00:00Z; } > "$STUB/tf.out"
plain s7
start "$I" "$WORK/s7a.out" --doc "$FD"
wait_cond have_state || fail "(S7) the first wave was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S7) the first wave establishes a prior failure of each key" \
    "WAKE t3-failed-batch count=3 classes=runtime_request,usage_limit threads=$KP-901@ta,$KP-901@ta,$KP-901@ta" "$(wakes "$WORK/s7a.out")"
stop_waiter "$WPID"
set_now $((T0 + 100))
{ row 901 ta run:ta:4 runtime_request approval_pending; row 901 ta run:ta:5 usage_limit usage_cap -; row 901 ta run:ta:6 usage_limit usage_cap_b 2026-12-05T12:00:00Z; } > "$STUB/tf.out"
start "$I" "$WORK/s7b.out" --doc "$FD"
wait_cond have_state || fail "(S7) the unsuppressed failures were never recorded"
set_now $((T0 + 125))
wait_exit "$WPID"
check "(S7) a pending runtime_request and an unarmed usage_limit on new runs are never suppressed; an armed usage_limit repeat is" \
    "WAKE t3-failed-batch count=2 classes=runtime_request,usage_limit threads=$KP-901@ta,$KP-901@ta repeats_suppressed=1" "$(wakes "$WORK/s7b.out")"
stop_waiter "$WPID"

reset_case
{ row 901 ta run:ta:1 rate_limit 429; row 902 tb run:tb:1 rate_limit 429; } > "$STUB/tf.out"
plain s8
HIMMEL_T3_FAIL_WAVE_OFF=1 start "$I" "$WORK/s8.out" --doc "$FD"
wait_exit "$WPID"
check "(S8) the kill-switch wakes each failure alone with no clock advance" \
    "0|WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429|WAKE t3-failed $KP-902 tb run=run:tb:1 class=rate_limit code=429" \
    "$rc|$(wakes "$WORK/s8.out")"
check "(S8) the kill-switch records no wave state" "" "$(ls "$I.wait.t3fail.state" 2>/dev/null)"
stop_waiter "$WPID"
row 901 ta run:ta:9 rate_limit 429 > "$STUB/tf.out"
HIMMEL_T3_FAIL_WAVE_OFF=1 start "$I" "$WORK/s8b.out" --doc "$FD"
wait_exit "$WPID"
check "(S8) the kill-switch does not suppress a same-key repeat" \
    "WAKE t3-failed $KP-901 ta run=run:ta:9 class=rate_limit code=429" "$(wakes "$WORK/s8b.out")"
stop_waiter "$WPID"

reset_case
plain s8c
printf '%s %s\n%s\n%s\n' "$T0" "$T0" "$KP-901 ta run:ta:1 rate_limit 429 -" "$KP-902 tb run:tb:1 rate_limit 429 -" > "$I.wait.t3fail.state"
HIMMEL_T3_FAIL_WAVE_OFF=1 start "$I" "$WORK/s8c.out" --doc "$FD"
wait_exit "$WPID"
check "(S8) the kill-switch flushes an already persisted wave as individual wakes at once" \
    "0|WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429|WAKE t3-failed $KP-902 tb run=run:tb:1 class=rate_limit code=429" \
    "$rc|$(wakes "$WORK/s8c.out")"
check "(S8) the flushed wave state is gone" "" "$(ls "$I.wait.t3fail.state" 2>/dev/null)"
check "(S8) the flushed runs are recorded as seen" "ta run:ta:1|tb run:tb:1" "$(paste -sd'|' - < "$I.wait.t3fail.seen")"
stop_waiter "$WPID"

reset_case
plain s8e
mkdir "$I.wait.t3fail.seen"
printf '%s %s\n%s\n' "$T0" "$T0" "$KP-901 ta run:ta:1 rate_limit 429 -" > "$I.wait.t3fail.state"
set_now $((T0 + 500))
HIMMEL_T3_FAIL_WAVE_OFF=1 start "$I" "$WORK/s8e.out" --doc "$FD"
wait_cond have_calls 3 || fail "(S8) the helper did not run three times"
check "(S8) a seen ledger that cannot be written keeps the persisted wave and wakes nothing" "running|0|kept" \
    "$(still_running "$WPID")|$(nwakes "$WORK/s8e.out")|$([ -s "$I.wait.t3fail.state" ] && echo kept)"
stop_waiter "$WPID"

reset_case
row 903 tc run:tc:1 rate_limit 429 > "$STUB/tf.out"
plain s8d
printf '%s %s\n%s\n' "$T0" "$T0" "$KP-901 ta run:ta:1 rate_limit 429 -" > "$I.wait.t3fail.state"
HIMMEL_T3_FAIL_WAVE_OFF=1 start "$I" "$WORK/s8d.out" --doc "$FD"
wait_exit "$WPID"
check "(S8) a fresh failure never postpones an older persisted wave under the kill-switch" \
    "WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429|WAKE t3-failed $KP-903 tc run=run:tc:1 class=rate_limit code=429" "$(wakes "$WORK/s8d.out")"
stop_waiter "$WPID"

reset_case
plain s9
printf '%s %s\n%s\n%s\n' "$T0" "$((T0 + 115))" "$KP-901 ta run:ta:1 rate_limit 429 -" "$KP-902 tb run:tb:1 rate_limit 429 -" > "$I.wait.t3fail.state"
set_now $((T0 + 121))
start "$I" "$WORK/s9.out" --doc "$FD"
wait_exit "$WPID"
check "(S9) a wave open for the max window flushes though a failure arrived 6 s ago" \
    "WAKE t3-failed-batch count=2 classes=rate_limit threads=$KP-901@ta,$KP-902@tb" "$(wakes "$WORK/s9.out")"
stop_waiter "$WPID"

reset_case
{ row 901 ta run:ta:1 rate_limit 429; printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$KP-902" "tb" "run:tb:1" "rate limit" "429" "-"; printf '%s\t%s\t%s\t%s\t%s\t%s\n' "bad" "tc" "run:tc:1" "rate_limit" "429" "-"; } > "$STUB/tf.out"
plain s10
start "$I" "$WORK/s10.out" --doc "$FD"
wait_cond have_state || fail "(S10) the valid failure was never recorded"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S10) rows with unsafe or malformed fields are dropped" \
    "WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429" "$(wakes "$WORK/s10.out")"
stop_waiter "$WPID"

reset_case
echo 2 > "$STUB/tf.rc"
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s11
start "$I" "$WORK/s11.out" --doc "$FD"
wait_cond have_calls 3 || fail "the helper did not run 3 times (line $LINENO)"
check "(S11) a failed helper run records nothing and wakes nothing" "running|0|none" "$(still_running "$WPID")|$(nwakes "$WORK/s11.out")|$(ls "$I.wait.t3fail.state" 2>/dev/null || echo none)"
stop_waiter "$WPID"

reset_case
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s12
start "$I" "$WORK/s12.out" --doc "$FD"
wait_cond have_state || fail "(S12) the first failure was never recorded"
set_now $((T0 + 15))
{ row 901 ta run:ta:1 rate_limit 429; row 902 tb run:tb:1 provider_error 503; } > "$STUB/tf.out"
two_rows() { [ "$(sed 1d "$I.wait.t3fail.state" | wc -l | tr -d '[:space:]')" -ge 2 ]; }
wait_cond two_rows || fail "(S12) the second failure never joined the wave"
set_now $((T0 + 30))
passes="$(calls)"
more_calls() { [ "$(calls)" -gt "$((passes + 1))" ]; }
wait_cond more_calls || fail "(S12) no further sampled pass ran"
check "(S12) 30 s after the first and 15 s after the latest failure the wave is still open" "running|0" "$(still_running "$WPID")|$(nwakes "$WORK/s12.out")"
set_now $((T0 + 36))
wait_exit "$WPID"
check "(S12) a new failure extended the quiet window; the wave flushes 21 s after the latest" \
    "WAKE t3-failed-batch count=2 classes=rate_limit,provider_error threads=$KP-901@ta,$KP-902@tb" "$(wakes "$WORK/s12.out")"
stop_waiter "$WPID"

reset_case
row 901 ta run:ta:1 rate_limit 429 > "$STUB/tf.out"
plain s13
printf '%s %s\n%s\n' "$T0" "$T0" "$KP-901 ta run:ta:1 rate_limit 429 -" > "$I.wait.t3fail.state"
start "$I" "$WORK/s13.out" --doc "$FD"
wait_cond have_calls 2 || fail "(S13) the helper did not run twice"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S13) a run already in the persisted wave is not added a second time after a crash before the seen write" \
    "WAKE t3-failed $KP-901 ta run=run:ta:1 class=rate_limit code=429" "$(wakes "$WORK/s13.out")"
stop_waiter "$WPID"

reset_case
plain s14
PROJ="$WORK/s14proj/himmel"; mkdir -p "$PROJ"
FD="$PROJ/chief.md"; printf '# chief\n\n## Results\n' > "$FD"
printf '{"workers":[{"t3_thread":"td"}]}\n' > "$PROJ/chief.fleet.json"
DB="$WORK/s14proj/state.db"
sqlite3 "$DB" <<SQL || fail "(S14) the fixture database was not built"
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);
INSERT INTO projection_projects VALUES ('p', '$PROJ', NULL);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
INSERT INTO orchestration_v2_projection_threads VALUES ('td', 'p', '$KP-904 worker', NULL, '2026-12-01', NULL, NULL, '{}');
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT, completed_at TEXT);
INSERT INTO orchestration_v2_projection_runs VALUES ('run:td:4', 'td', 4, 'failed', '2026-12-02');
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, run_id TEXT, type TEXT, payload_json TEXT, updated_at TEXT);
INSERT INTO orchestration_v2_projection_turn_items VALUES ('i', 'run:td:4', 'error', '{"failure":{"class":"rate_limit","code":"429","message":"x"}}', '2026-12-02');
SQL
export T3_CTX_DB="$DB" T3_SEND_PROJECT="$PROJ"
unset CHIEF_WAIT_T3_FAIL
start "$I" "$WORK/s14.out" --doc "$FD"
export CHIEF_WAIT_T3_FAIL="$STUB/tf.sh"
wait_cond have_state || fail "(S14) the default projection recorded no failure"
set_now $((T0 + 21))
wait_exit "$WPID"
check "(S14) an unset CHIEF_WAIT_T3_FAIL reads failures from the T3 database" \
    "WAKE t3-failed $KP-904 td run=r4 class=rate_limit code=429" "$(wakes "$WORK/s14.out")"
stop_waiter "$WPID"

reset_case
plain s15
FD="$PROJ/chief.md"
rm -f "$STUB/tf.default.calls"
export CHIEF_WAIT_T3_FAIL=""
start "$I" "$WORK/s15.out" --doc "$FD"
export CHIEF_WAIT_T3_FAIL="$STUB/tf.sh"
sleep 1.5
check "(S15) an empty CHIEF_WAIT_T3_FAIL disables the failure read even with a failing run in the database" "none|0" "$(have_state && echo recorded || echo none)|$(nwakes "$WORK/s15.out")"
stop_waiter "$WPID"


printf '\n%s failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
