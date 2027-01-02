#!/usr/bin/env bash
# test-doctor-cadence.sh — scripts/doctor-cadence.sh: the daily
# himmel-doctor run, its Telegram alert on a FAIL or a NEW WARN, and the
# statusline segment that reads its state file. Hermetic: sandboxed HOME, a
# stubbed doctor, a stubbed Telegram sender, a stubbed crontab. Never touches
# the real station, never arms anything, never sends a message.
# Exit: 0 = all pass, 1 = a case failed.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_ROOT="$(cd "$DIR/.." && pwd)"
# shellcheck source=lib/timeout-bin.sh
. "$DIR/lib/timeout-bin.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

W="$(mktemp -d)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
unset HIMMEL_DOCTOR_STATE_DIR CADENCE_ALERT_FILE CADENCE_ALERT_DEDUPE_DIR HIMMEL_CONFIG_DIR DOCTORCAD_WORKTREE_PRUNE

P="$W/primary"; WT="$W/wt"
mkdir -p "$P/scripts/luna" "$P/scripts/lib"
git init -q "$P"
cp "$REAL_ROOT/scripts/lib/prim.sh" "$REAL_ROOT/scripts/lib/canon-path.sh" "$P/scripts/lib/"
cp "$DIR/doctor-cadence.sh" "$P/scripts/doctor-cadence.sh" 2>/dev/null || true
cp "$DIR/doctor-counts.sh" "$P/scripts/doctor-counts.sh" 2>/dev/null || true
cp "$REAL_ROOT/scripts/lib/crontab-locked-rmw.sh" "$P/scripts/lib/"
cp "$REAL_ROOT/scripts/lib/worktree-ceiling.sh" "$REAL_ROOT/scripts/lib/load-dotenv.sh" "$P/scripts/lib/"
cp "$REAL_ROOT/scripts/luna/cadence-alert.sh" "$P/scripts/luna/cadence-alert.sh"
cp "$REAL_ROOT/scripts/lib/api-credit-state.mjs" "$REAL_ROOT/scripts/lib/dir-lock.mjs" "$P/scripts/lib/"
cat > "$P/scripts/himmel-doctor.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$PWD" "$0" "$*" >> "$STUB_WHERE"
if [ -n "${STUB_GATE:-}" ]; then
    i=0
    while [ ! -f "$STUB_GATE" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
    [ -f "$STUB_GATE" ] || exit 1
fi
[ -z "${GC_STUB_LOG:-}" ] || echo doctor >> "$GC_STUB_LOG"
cat "$STUB_OUT"
SH
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
git -C "$P" worktree add -q "$WT" -b wt-branch

SENT="$W/sent.log"; : > "$SENT"
cat > "$W/send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$SENT"
SH
chmod +x "$W/send.sh"
export SENT STUB_OUT="$W/doctor.out" STUB_WHERE="$W/where.log" CADENCE_ALERT_SEND_CMD="$W/send.sh"
STATE="$HOME/.himmel/state/doctor-cadence"

doctor_out() {
    { echo "himmel-doctor — Linux"; echo
      local i nf=0 nw=0
      for i in $1; do echo "FAIL $i: broken"; echo "       → fix it"; nf=$((nf+1)); done
      for i in $2; do echo "WARN $i: iffy"; nw=$((nw+1)); done
      echo "OK   C99-fine: fine"
      echo; echo "Summary: $nf FAIL  $nw WARN  0 INFO"; } > "$STUB_OUT"
}
run_cad() { bash "${1:-$P}/scripts/doctor-cadence.sh" run >/dev/null 2>&1; }
run_cad_ok() { run_cad; check "$1 exits 0" 0 "$?"; }
kill_cad() {
    local pid pgid rc i=0 live
    : > "$STUB_WHERE"
    export STUB_GATE="$W/killed.release"
    set -m
    run_cad & pid=$!
    set +m
    while [ ! -s "$STUB_WHERE" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
    pgid="$(ps -o pgid= -p "$pid" | tr -d ' ')"
    if [ "$pgid" != "$pid" ] || [ ! -s "$STUB_WHERE" ]; then
        touch "$STUB_GATE"; wait "$pid"; unset STUB_GATE
        return 2
    fi
    kill -KILL -- "-$pid"
    wait "$pid" 2>/dev/null; rc=$?
    unset STUB_GATE
    i=0
    while [ "$i" -lt 100 ]; do
        live="$(ps -eo pgid=,stat= | awk -v g="$pid" '$1 == g && $2 !~ /^Z/ {n++} END {print n+0}')" || return 2
        [ "$live" -eq 0 ] && return "$rc"
        sleep 0.05; i=$((i + 1))
    done
    return 2
}
sent_n() { wc -l < "$SENT" | tr -d ' '; }

now="$(date +%s)"
DAY=86400
midnight=$((now - now % DAY))
acct() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","cap_usd":"50.00","reset_at":"2099-01-01T00:00:00Z"}' "$1" "$1"; }
reading() { printf '"%s":{"organization_id":"org-%s","cycle_id":"c","grant_usd":"50.00","remaining_usd":"%s","starts_at":%s,"expires_at":%s,"observed_at":%s,"reconciled_spent_usd":"0","exclusive_org":true,"discrepancy":false,"source":"operator-console-snapshot"}' "$1" "$1" "$2" "$((midnight - 21 * DAY))" "$((midnight + $3 * DAY))" "$now"; }
{ printf '{"version":1,"ledger_path":"%s/credit-ledger.json","accounts":{' "$W"; acct A; printf ','; acct B; printf ','; acct C; printf ','; acct D; printf '}}\n'; } > "$W/credit-config.json"
{ printf '{"version":1,"accounts":{'; reading A 0 9; printf ','; reading B 20.00 9; printf ','; reading C 40.00 5; printf ','; reading D 30.00 9; printf '}}\n'; } > "$W/credit-snapshot.json"
cat > "$W/credit-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$HIMMEL_ALERT_KIND" "$1" >> "$CREDIT_SENT"
SH
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/send-fails.sh"
chmod +x "$W/credit-send.sh" "$W/send-fails.sh"
export CREDIT_SENT="$W/credit-sent.log"; : > "$CREDIT_SENT"
credit_alert() { printf 'cadence:api-credit|api-credit: prepaid API credit lapses unused on %s. Cause: at the present pace it will not be spent in time. Blocks: nothing. Do: open the Status page. Log: the Status page\n' "$(node -e 'console.log(new Date(process.argv[1] * 1000).toISOString().slice(0, 10))' "$((midnight + $1 * DAY))")"; }
credit_cad() { HIMMEL_API_CREDIT_CONFIG="$W/credit-config.json" HIMMEL_API_CREDIT_SNAPSHOT="$W/credit-snapshot.json" CADENCE_ALERT_SEND_CMD="$1" run_cad; }
doctor_out "" ""
credit_cad "$W/send-fails.sh"; check "a failed credit alert leaves the run rc 0" 0 "$?"
: > "$STUB_OUT"
credit_cad "$W/credit-send.sh"
check "a failed send is tried again: one alert for each expiry date, no amount and no account, even when the doctor crashes" "$(credit_alert 5; credit_alert 9)" "$(grep api-credit "$CREDIT_SENT")"
doctor_out "" ""
credit_cad "$W/credit-send.sh"; check "a run with credit about to lapse exits 0" 0 "$?"
check "a later run sends no credit alert again" "$(credit_alert 5; credit_alert 9)" "$(grep api-credit "$CREDIT_SENT")"

cat > "$W/old-sink.sh" <<'SH'
#!/usr/bin/env bash
dir="$HOME/.himmel/state/cadence-alert-sent"; mkdir -p "$dir"
mark="$dir/$2.$(printf '%s' "$3" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-16)"
[ ! -e "$mark" ] || exit 0
HIMMEL_ALERT_KIND="cadence:$2" "$CADENCE_ALERT_SEND_CMD" "$2: $3. Cause: $5. Do: $6. Log: $4" && : > "$mark"
SH
cat > "$W/old-job.sh" <<'SH'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
for day in $(node "$here/../lib/api-credit-state.mjs" expiry --due); do
    CADENCE_ALERT_FILE=/dev/null bash "$here/../luna/cadence-alert.sh" fail api-credit "prepaid API credit lapses unused on $day" "the Status page" "at the present pace it will not be spent in time. Blocks: nothing" "open the Status page"
done
SH
cat > "$W/old-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$HIMMEL_ALERT_KIND" "$1" >> "$CREDIT_SENT"
i=0
while [ ! -e "$CREDIT_SENT.go" ] && [ "$i" -lt 3000 ]; do sleep 0.1; i=$((i + 1)); done
SH
chmod +x "$W/old-send.sh"
mkdir -p "$P/scripts/handover"
mkdir -p "$W/no-sleep"; printf '%s\n' '#!/bin/sh' "echo \"\$1\" >> \"$W/slept\"" > "$W/no-sleep/sleep"; chmod +x "$W/no-sleep/sleep"
for left in job sink stuck; do
    rm -rf "$HOME/.himmel" "$CREDIT_SENT.go"; : > "$CREDIT_SENT"
    cp "$W/old-job.sh" "$P/scripts/handover/morning-report-cadence.sh"
    mv "$P/scripts/luna/cadence-alert.sh" "$W/new-sink.sh"; cp "$W/old-sink.sh" "$P/scripts/luna/cadence-alert.sh"
    HIMMEL_API_CREDIT_CONFIG="$W/credit-config.json" HIMMEL_API_CREDIT_SNAPSHOT="$W/credit-snapshot.json" CADENCE_ALERT_SEND_CMD="$W/old-send.sh" \
        bash "$P/scripts/handover/morning-report-cadence.sh" run >/dev/null 2>&1 & old_pid=$!
    i=0; while [ ! -s "$CREDIT_SENT" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    rm -f "$P/scripts/handover/morning-report-cadence.sh" "$P/scripts/luna/cadence-alert.sh"; mv "$W/new-sink.sh" "$P/scripts/luna/cadence-alert.sh"
    [ "$left" = job ] || { kill -9 "$old_pid"; wait "$old_pid" 2>/dev/null; }
    if [ "$left" = stuck ]; then
        : > "$W/slept"
        PATH="$W/no-sleep:$PATH" credit_cad "$W/credit-send.sh"
        check "an old sender that hangs: the health check stops waiting after 60 waits of two seconds" 60 "$(grep -cx 2 "$W/slept")"
        for day in 5 9; do
            n="$(grep -cxF -- "$(credit_alert "$day")" "$CREDIT_SENT")"
            [ "$n" -ge 1 ] && [ "$n" -le 2 ] && pass "an old sender that hangs: the alert for day $day arrives at least once and at most twice ($n)" || fail "an old sender that hangs: the alert for day $day arrives at least once and at most twice (got $n)"
        done
        : > "$CREDIT_SENT.go"
        i=0; while [[ "$(ps -ww -U "$(id -u)" -o args=)" == *"$P/scripts/handover/../luna/cadence-alert.sh fail"* ]] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
        continue
    fi
    credit_cad "$W/credit-send.sh" & cad_pid=$!
    sleep 2
    check "an update during the old job's send ($left still running): the health check sends nothing beside it" 1 "$(grep -c api-credit "$CREDIT_SENT")"
    : > "$CREDIT_SENT.go"; wait "$old_pid" 2>/dev/null; wait "$cad_pid"
    check "the same health check run ($left) brings it to one alert for each expiry date, so one that lapses before the next run is not missed" "$(credit_alert 5; credit_alert 9)" "$(sort "$CREDIT_SENT")"
done
rmdir "$P/scripts/handover"
rm -rf "$HOME/.himmel"; : > "$CREDIT_SENT"; : > "$W/slept"
mkdir -p "$W/other/scripts/handover"
printf '#!/usr/bin/env bash\nwhile [ ! -e "%s" ]; do sleep 0.1; done\n' "$W/other.go" > "$W/other/scripts/handover/morning-report-cadence.sh"
bash "$W/other/scripts/handover/morning-report-cadence.sh" run & old_pid=$!
PATH="$W/no-sleep:$PATH" credit_cad "$W/credit-send.sh"
check "an old job of another checkout neither stops nor delays the credit alerts" "$(credit_alert 5; credit_alert 9) waits=0" "$(sort "$CREDIT_SENT") waits=$(grep -cx 2 "$W/slept")"
: > "$W/other.go"; wait "$old_pid"
rm -rf "$HOME/.himmel"; : > "$SENT"; : > "$STUB_WHERE"

doctor_out "C16-hooks" ""
run_cad
check "first run with a FAIL sends one alert" 1 "$(sent_n)"
grep -q 'C16-hooks' "$SENT" && pass "alert names the FAIL id" || fail "alert names the FAIL id"

run_cad
check "identical second run sends no alert" 1 "$(sent_n)"

doctor_out "C16-hooks" "C3-new"
run_cad
check "a new WARN id sends an alert" 2 "$(sent_n)"
grep -q 'C3-new' < <(tail -1 "$SENT") && pass "alert names the new WARN" || fail "alert names the new WARN"

doctor_out "C16-hooks" ""
run_cad
check "a WARN that disappears sends no alert" 2 "$(sent_n)"

check "counts file reflects the last run" "fail=1 warn=0" "$(cat "$STATE/counts" 2>/dev/null)"
[ -s "$STATE/alerted.tsv" ] && pass "alert baseline kept" || fail "alert baseline kept"
check "last.tsv and counts come from the same run" "FAIL C16-hooks" "$(cat "$STATE/last.tsv" 2>/dev/null)"

rm -rf "$STATE"; : > "$SENT"
doctor_out "C16-hooks" ""; run_cad
doctor_out "C16-hooks" "C5-drift"; run_cad
check "a WARN under a new id alerts" 2 "$(sent_n)"
rewarn() { sed "s/^WARN C5-drift: .*/WARN C5-drift: $1/" "$STUB_OUT" > "$STUB_OUT.n" && mv "$STUB_OUT.n" "$STUB_OUT"; }
rewarn 'iffy about pluginA'; run_cad
check "a changed finding under the same check id alerts again" 3 "$(sent_n)"
run_cad
check "a repeat of the same finding does not alert" 3 "$(sent_n)"
rewarn 'iffy about pluginA, stuck 5h'; run_cad
rewarn 'iffy about pluginA, stuck 9h'; run_cad
check "an age that only grew does not re-alert" 4 "$(sent_n)"
printf '%s\n' 'FAIL C16-hooks' 'WARN C5-drift' > "$STATE/alerted.tsv"; run_cad
check "a legacy alerted.tsv row (no hash) still silences its id" 4 "$(sent_n)"

: > "$SENT"; doctor_out "C16-hooks" ""; run_cad
n0="$(sent_n)"
# shellcheck source=doctor-counts.sh
. "$DIR/doctor-counts.sh" 2>/dev/null
printf 'FAIL C16-hooks\nFAIL C77-adhoc\n' > "$W/adhoc.keys"
doctor_state_publish "$STATE" "$W/adhoc.keys" 2 0
check "doctor_state_publish writes last.tsv and counts together" "fail=2 warn=0" "$(cat "$STATE/counts")"
doctor_out "C16-hooks C77-adhoc" ""; run_cad
check "a finding first seen by an ad-hoc run still alerts the cadence once" "$((n0 + 1))" "$(sent_n)"
last_alert="$(tail -1 "$SENT")"
case "$last_alert" in *C77-adhoc*) pass "that alert names the ad-hoc finding" ;; *) fail "that alert names the ad-hoc finding" ;; esac
run_cad
check "the next identical cadence run does not alert again" "$((n0 + 1))" "$(sent_n)"

rm -rf "$STATE"; : > "$SENT"
doctor_out "" "C3-old C4-old"
run_cad
check "first run with only WARNs is a baseline (no alert)" 0 "$(sent_n)"

: > "$STUB_WHERE"
run_cad "$WT"
grep -q "^$P|$P/scripts/himmel-doctor.sh|" "$STUB_WHERE" && pass "worktree run executes the PRIMARY's doctor from the primary" \
    || fail "worktree run executes the PRIMARY's doctor (saw: $(cat "$STUB_WHERE"))"

: > "$SENT"; before="$(cat "$STATE/counts")"
echo "boom" > "$STUB_OUT"
run_cad
check "crashed doctor sends one alert" 1 "$(sent_n)"
check "crashed doctor leaves the counts file alone" "$before" "$(cat "$STATE/counts")"

rm -rf "$STATE" "$HOME/.himmel/state/cadence-alert-sent"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the 3-WARN baseline run"
cat > "$STUB_OUT" <<'OUT'
himmel-doctor — Linux

WARN C15-plugins: 3 plugin(s) enabled beyond the lean floor (context cost at session start): a, b, c
       → trim enabledPlugins to the lean set   # or run /profile
WARN C23-unlanded: 2 aged unlanded local branch(es) (of 5 unlanded, 121 landed-elsewhere, 32 stale) — work committed but never opened as a PR, sitting past the age threshold
       → bash scripts/unlanded-work.sh   # review, then open PRs or drop
WARN C24-cadence: a cadence row calls a path that does not exist
       → bash scripts/luna/qmd-cadence.sh arm
OK   C99-fine: fine

Summary: 0 FAIL  3 WARN  0 INFO
OUT
run_cad_ok "the 3-WARN run"
plain="$(tail -1 "$SENT")"
case "$plain" in "himmel-doctor: 3 new findings: "*) pass "doctor alert opens with the plain count" ;; *) fail "doctor alert opens with the plain count (got: $plain)" ;; esac
case "$plain" in *"WARN C23-unlanded: 2 aged unlanded local branch(es)"*) pass "doctor alert carries the check's text" ;; *) fail "doctor alert carries the check's text (got: $plain)" ;; esac
case "$plain" in *"WARN C15-plugins: 3 plugin(s) enabled beyond the lean floor"*) pass "doctor alert carries every new WARN's text" ;; *) fail "doctor alert carries every new WARN's text (got: $plain)" ;; esac
case "$plain" in *". Do: trim enabledPlugins to the lean set. Log: $STATE/last-run.log") pass "doctor alert ends in the next step and the log" ;; *) fail "doctor alert ends in the next step and the log (got: $plain)" ;; esac

rm -rf "$STATE" "$HOME/.himmel/state/cadence-alert-sent"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the split baseline run"
cat > "$W/send-kind.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$HIMMEL_ALERT_KIND" "$1" >> "$SENT"
SH
chmod +x "$W/send-kind.sh"
: > "$SENT"
doctor_out "C1-new" "C99-base C2-new"
CADENCE_ALERT_SEND_CMD="$W/send-kind.sh" run_cad; check "the split run exits 0" 0 "$?"
check "a FAIL and a WARN send two lines" 2 "$(sent_n)"
case "$(grep '^doctor-fail|' "$SENT")" in *"FAIL C1-new: broken"*) pass "the new FAIL goes out as doctor-fail" ;; *) fail "the new FAIL goes out as doctor-fail (got: $(cat "$SENT"))" ;; esac
case "$(grep '^cadence:himmel-doctor|' "$SENT")" in *"WARN C2-new: iffy"*) pass "the new WARN goes out as cadence:himmel-doctor" ;; *) fail "the new WARN goes out as cadence:himmel-doctor (got: $(cat "$SENT"))" ;; esac
case "$(grep '^doctor-fail|' "$SENT")" in *"C2-new"*) fail "the FAIL line carries no WARN" ;; *) pass "the FAIL line carries no WARN" ;; esac

long_out() {
    local i pad
    pad="$(printf 'x%.0s' $(seq 1 300))"
    { echo "himmel-doctor — Linux"; echo
      for i in $(seq 1 "$1"); do echo "FAIL C$i-long: $pad"; echo "       → fix it"; done
      echo; echo "Summary: $1 FAIL  0 WARN  0 INFO"; } > "$STUB_OUT"
}
rm -rf "$STATE"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the many-findings baseline run"
long_out 20; run_cad_ok "the 20-finding run"
check "20 new findings send one message" 1 "$(sent_n)"
big="$(tail -1 "$SENT")"
[ "${#big}" -lt 4096 ] && pass "20 new findings fit one Telegram message (${#big} chars)" || fail "20 new findings fit one Telegram message (${#big} chars)"
case "$big" in *"; +3 more, see $STATE/last-run.log"*) pass "20 findings name the 3 omitted" ;; *) fail "20 findings name the 3 omitted (got: ${big: -200})" ;; esac
rm -rf "$STATE"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the 60-finding baseline run"
long_out 60; run_cad_ok "the 60-finding run"
check "60 new findings send one message" 1 "$(sent_n)"
big="$(tail -1 "$SENT")"
[ "${#big}" -lt 4096 ] && pass "60 new findings fit one Telegram message (${#big} chars)" || fail "60 new findings fit one Telegram message (${#big} chars)"
case "$big" in *"; +43 more, see $STATE/last-run.log"*) pass "the overflow is a '+N more, see <log>' tail" ;; *) fail "the overflow is a '+N more, see <log>' tail (got: ${big: -200})" ;; esac

reason300="$(printf 'r%.0s' $(seq 1 300))"
rm -rf "$W/sent300"; : > "$SENT"
err="$(CADENCE_ALERT_DEDUPE_DIR="$W/sent300" CADENCE_ALERT_FILE="$W/a300.log" bash "$P/scripts/luna/cadence-alert.sh" fail legx "$reason300" /x.log 2>&1)"
check "a 300-character reason writes its sentinel without error" "" "$err"
CADENCE_ALERT_DEDUPE_DIR="$W/sent300" CADENCE_ALERT_FILE="$W/a300.log" bash "$P/scripts/luna/cadence-alert.sh" fail legx "$reason300" /x.log 2>/dev/null
check "a repeat of the 300-character reason sends once" 1 "$(sent_n)"

printf '#!/usr/bin/env bash\nexit 1\n' > "$W/send-fail.sh"; chmod +x "$W/send-fail.sh"
rm -rf "$STATE"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the failed-send baseline run"
before="$(cat "$STATE/alerted.tsv")"
doctor_out "C55-new" "C99-base"
CADENCE_ALERT_SEND_CMD="$W/send-fail.sh" run_cad
check "a failed send makes the run exit 1" 1 "$?"
check "a failed send leaves the alert baseline unchanged" "$before" "$(cat "$STATE/alerted.tsv")"
run_cad_ok "the retry run"
check "the next run retries the undelivered alert" 1 "$(sent_n)"
case "$(tail -1 "$SENT")" in *C55-new*) pass "the retried alert names the finding" ;; *) fail "the retried alert names the finding" ;; esac
case "$(cat "$STATE/alerted.tsv")" in *C55-new*) pass "a delivered send advances the baseline" ;; *) fail "a delivered send advances the baseline" ;; esac
cat > "$W/send-warn-down.sh" <<'SH'
#!/usr/bin/env bash
[ "$HIMMEL_ALERT_KIND" = cadence:himmel-doctor ] && [ -e "$WARN_DOWN" ] && exit 1
printf '%s|%s\n' "$HIMMEL_ALERT_KIND" "$1" >> "$SENT"
SH
chmod +x "$W/send-warn-down.sh"
rm -rf "$STATE" "$HOME/.himmel/state/cadence-alert-sent"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the per-kind baseline run"
doctor_out "C1-new" "C99-base C2-new"
export WARN_DOWN="$W/warn-down"; : > "$WARN_DOWN"
CADENCE_ALERT_SEND_CMD="$W/send-warn-down.sh" run_cad
check "a WARN send that fails makes the run exit 1" 1 "$?"
check "the FAIL went out in that run" 1 "$(grep -c '^doctor-fail|' "$SENT")"
rm -f "$WARN_DOWN"; : > "$SENT"
CADENCE_ALERT_SEND_CMD="$W/send-warn-down.sh" run_cad_ok "the run after the WARN sender recovers"
check "the next run re-sends only the WARN" 1 "$(sent_n)"
case "$(cat "$SENT")" in "cadence:himmel-doctor|"*"C2-new"*) pass "the re-sent line is the WARN" ;; *) fail "the re-sent line is the WARN (got: $(cat "$SENT"))" ;; esac
if [ "$(id -u)" -ne 0 ]; then
    rm -rf "$STATE" "$HOME/.himmel/state/cadence-alert-sent"; : > "$SENT"
    doctor_out "" "C99-base"; run_cad_ok "the unreadable-baseline run's baseline"
    before="$(cat "$STATE/alerted.tsv")"
    doctor_out "C1-new" "C99-base C2-new"
    : > "$WARN_DOWN"; chmod 000 "$STATE/alerted.tsv"
    CADENCE_ALERT_SEND_CMD="$W/send-warn-down.sh" run_cad
    check "a baseline that cannot be read makes the run exit 1" 1 "$?"
    chmod 600 "$STATE/alerted.tsv"; rm -f "$WARN_DOWN"
    check "a baseline read error publishes nothing: the old baseline stays" "$before" "$(cat "$STATE/alerted.tsv")"
fi
mkdir -p "$W/mvfail"
cat > "$W/mvfail/mv" <<'SH'
#!/bin/sh
for last; do :; done
case "$last" in */alerted.tsv) exit 1 ;; esac
exec /bin/mv "$@"
SH
chmod +x "$W/mvfail/mv"
rm -rf "$STATE" "$HOME/.himmel/state/cadence-alert-sent"; : > "$SENT"
doctor_out "" "C99-base"; run_cad_ok "the publish-failure baseline run"
before="$(cat "$STATE/alerted.tsv")"
doctor_out "C1-new" "C99-base"
PATH="$W/mvfail:$PATH" run_cad
check "a baseline that cannot be published makes the run exit 1" 1 "$?"
check "and the old baseline stays" "$before" "$(cat "$STATE/alerted.tsv")"
check "the failed-publish run did send the alert" 1 "$(sent_n)"
: > "$SENT"; run_cad_ok "the run after the publish recovers"
check "the next run re-sends the alert whose baseline was not published" 1 "$(sent_n)"
CADENCE_ALERT_SEND_CMD="$W/send-fail.sh" CADENCE_ALERT_DEDUPE_DIR="$W/sent-rc" CADENCE_ALERT_FILE="$W/a-rc.log" bash "$P/scripts/luna/cadence-alert.sh" fail legy why /x.log 2>/dev/null
check "a failed send exits 0 by default" 0 "$?"
CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 CADENCE_ALERT_SEND_CMD="$W/send-fail.sh" CADENCE_ALERT_DEDUPE_DIR="$W/sent-rc" CADENCE_ALERT_FILE="$W/a-rc.log" bash "$P/scripts/luna/cadence-alert.sh" fail legy why /x.log 2>/dev/null
check "a failed send exits 1 when the caller opts in" 1 "$?"
CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 CADENCE_ALERT_DEDUPE_DIR="$W/sent-rc" CADENCE_ALERT_FILE="$W/a-rc.log" bash "$P/scripts/luna/cadence-alert.sh" fail legy why /x.log 2>/dev/null
check "a delivered send exits 0 when the caller opts in" 0 "$?"

cat > "$W/jira" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$JIRA_LOG"
case "$1" in
    list) cat "$JIRA_LIST_OUT" 2>/dev/null ;;
    create)
        if [ "${JIRA_CREATE_FAIL:-0}" = 1 ]; then
            printf 'jira: warning: title is short\n  Ticket title needs detail\nHTTP 403: plain text secret\nError: private body line\n' >&2
            exit 1
        fi
        if [ "${JIRA_CREATE_FAIL:-0}" = 503 ]; then
            printf 'jira: OUTCOME UNKNOWN: create may have succeeded (HTTP 503: secret plain gateway body)\nError: second body line\n' >&2
            exit 1
        fi
        if [ "${JIRA_CREATE_FAIL:-0}" = plain ]; then
            printf 'secret plain proxy body\n' >&2
            exit 1
        fi
        if [ "${JIRA_CREATE_FAIL:-0}" = nokey ]; then
            echo "ok without key"
            exit 0
        fi
        if [ "${JIRA_CREATE_FAIL:-0}" = partial ]; then
            echo "Created ACME-9002"
            printf 'jira: PARTIAL: Created ACME-9002 but transition to Backlog failed\n' >&2
            exit 1
        fi
        for heading in '## Impact' '## What' '## Why' '## Plan' '## DoD' '## Agent detail'; do
            case "$*" in *"$heading"*) ;; *) exit 1 ;; esac
        done
        echo "Created ACME-9001" ;;
esac
exit 0
SH
chmod +x "$W/jira"
export JIRA_PROJECT_KEY=ACME JIRA_LOG="$W/jira.log" JIRA_LIST_OUT="$W/jira-list.out" DOCTORCAD_JIRA_CMD="$W/jira"
jira_n() { grep -c "^$1" "$JIRA_LOG" 2>/dev/null || true; }
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-stuck"
run_cad
check "a first-seen WARN files no ticket" 0 "$(jira_n create)"
run_cad
check "the same WARN in a 2nd consecutive run files one ticket" 1 "$(jira_n create)"
check "ticketed.tsv records the filed ticket key" "$(printf 'C77-stuck\tACME-9001')" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
grep '^create.*C77-stuck' "$JIRA_LOG" >/dev/null && pass "the ticket names the check id" || fail "the ticket names the check id"
grep -e '--sector Visibility --backlog --proposed-version backlog --why' "$JIRA_LOG" >/dev/null && pass "the ticket is placed in the backlog" || fail "the ticket is placed in the backlog"
run_cad
check "a 3rd run does not file a second ticket" 1 "$(jira_n create)"
check "ticketed.tsv keeps the key across a 3rd run" "$(printf 'C77-stuck\tACME-9001')" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-fail"
run_cad
fail_err="$(JIRA_CREATE_FAIL=1 bash "$P/scripts/doctor-cadence.sh" run 2>&1)"
case "$fail_err" in
    *"jira create failed for C77-fail: HTTP 403"*) pass "a failed create prints the first HTTP status error past a multiline warning" ;;
    *) fail "a failed create prints the first HTTP status error past a multiline warning (got: $fail_err)" ;;
esac
case "$fail_err" in
    *"plain text secret"*|*"private body line"*) fail "a failed create leaked multiline HTTP response body: $fail_err" ;;
    *) pass "a failed create strips multiline plain-text HTTP response body after status code" ;;
esac
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-503"
run_cad
wrap_err="$(JIRA_CREATE_FAIL=503 bash "$P/scripts/doctor-cadence.sh" run 2>&1)"
case "$wrap_err" in
    *"jira create failed for C77-503: jira: OUTCOME UNKNOWN: create may have succeeded (HTTP 503"*) pass "a wrapped 503 create error keeps the wrapper and HTTP 503 status" ;;
    *) fail "a wrapped 503 create error keeps the wrapper and HTTP 503 status (got: $wrap_err)" ;;
esac
case "$wrap_err" in
    *"secret plain gateway body"*|*"second body line"*) fail "a wrapped 503 create error leaked plain-text response body: $wrap_err" ;;
    *) pass "a wrapped 503 create error strips plain-text response body after HTTP 503" ;;
esac
check "control: a failed create without a created key does not record the check in ticketed.tsv" "" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-plain"
run_cad
plain_err="$(JIRA_CREATE_FAIL=plain bash "$P/scripts/doctor-cadence.sh" run 2>&1)"
case "$plain_err" in
    *"jira create failed for C77-plain: exit 1"*) pass "a failed create without a jira/Error prefix logs only the exit code" ;;
    *) fail "a failed create without a jira/Error prefix logs only the exit code (got: $plain_err)" ;;
esac
case "$plain_err" in
    *"secret plain proxy body"*) fail "a failed create leaked plain-text response body: $plain_err" ;;
    *) pass "a failed create does not log raw plain-text response lines" ;;
esac
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-nokey"
run_cad
nokey_err="$(JIRA_CREATE_FAIL=nokey bash "$P/scripts/doctor-cadence.sh" run 2>&1)"
case "$nokey_err" in
    *"returned no ticket key for C77-nokey"*) pass "a keyless create prints a warning" ;;
    *) fail "a keyless create prints a warning (got: $nokey_err)" ;;
esac
check "a keyless create does not record a bare check id in ticketed.tsv" "" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C77-partial"
run_cad
partial_err="$(JIRA_CREATE_FAIL=partial bash "$P/scripts/doctor-cadence.sh" run 2>&1)"
case "$partial_err" in
    *"PARTIAL: Created ACME-9002"*) pass "a partial create prints the partial failure line" ;;
    *) fail "a partial create prints the partial failure line (got: $partial_err)" ;;
esac
check "a partial create still records the created key in ticketed.tsv" "$(printf 'C77-partial\tACME-9002')" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
rm -rf "$STATE"; : > "$JIRA_LOG"; printf 'ACME-123\tTask\tTo Do\t[doctor] C78-old persists\n' > "$JIRA_LIST_OUT"
doctor_out "" "C78-old"
run_cad; run_cad
check "an existing ticket is not re-filed" 0 "$(jira_n create)"
grep -q '^comment ACME-123' "$JIRA_LOG" && pass "the existing ticket gets a comment" || fail "the existing ticket gets a comment"
check "ticketed.tsv records the commented ticket key" "$(printf 'C78-old\tACME-123')" "$(cat "$STATE/ticketed.tsv" 2>/dev/null)"
export DOCTORCAD_MIRROR_DIR="$W/mirror"
mkdir -p "$DOCTORCAD_MIRROR_DIR"
printf '%s\n' '---' 'statusCategory: "In Progress"' '---' '# ACME-123: Existing tool health work' 'C78-old' > "$DOCTORCAD_MIRROR_DIR/ACME-123.md"
rm -rf "$STATE"; : > "$JIRA_LOG"
run_cad; run_cad
if grep -F 'key = ACME-123' "$JIRA_LOG" >/dev/null; then pass "mirror candidate checked before filing"; else fail "mirror candidate checked before filing"; fi
unset DOCTORCAD_MIRROR_DIR
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "C16-hooks" ""; run_cad; run_cad
check "a FAIL never files a ticket" 0 "$(jira_n create)"
doctor_out "" "C79-flap"; run_cad
doctor_out "" ""; run_cad
doctor_out "" "C79-flap"; run_cad
check "a WARN that left in between files no ticket" 0 "$(jira_n create)"
mkdir -p "$W/no-flock-bin"
for tool in awk bash cat cksum cut date dirname git grep head mkdir mktemp mv perl ps rm sed sleep sort stat touch tr; do
    ln -s "$(command -v "$tool")" "$W/no-flock-bin/$tool"
done
rm -rf "$STATE"; : > "$JIRA_LOG"; : > "$JIRA_LIST_OUT"
doctor_out "" "C80-overlap"; run_cad
: > "$STUB_WHERE"
mkdir -p "$P/scripts/audits"
export AUDITS="$W/audits.log" RUN_LOCK="$STATE/.run-lock"; : > "$AUDITS"
cat > "$P/scripts/audits/nightly.py" <<'PY'
import fcntl, os
with open(os.environ["RUN_LOCK"], "a") as lock:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        state = "free"
    except BlockingIOError:
        state = "held"
with open(os.environ["AUDITS"], "a") as out:
    out.write(state + "\n")
PY
export STUB_GATE="$W/doctor.release"
ln -s "$(command -v python3)" "$W/no-flock-bin/python3"
ln -s "$(command -v nice)" "$W/no-flock-bin/nice"
PATH="$W/no-flock-bin" run_cad & first_pid=$!
i=0
while [ ! -s "$STUB_WHERE" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
[ -s "$STUB_WHERE" ] && pass "first concurrent doctor started" || fail "first concurrent doctor started"
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 3} bash "$P/scripts/doctor-cadence.sh" run >/dev/null 2>&1; overlap_rc=$?
check "overlapping cadence exits cleanly" 0 "$overlap_rc"
check "overlapping cadence does not start a second doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
check "overlapping cadence does not start a second daily audit" 0 "$(wc -l < "$AUDITS" | tr -d ' ')"
PATH="$W/no-flock-bin" run_cad; check "Perl flock fallback exits cleanly on overlap" 0 $?
check "Perl flock fallback does not start a second doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
touch "$STUB_GATE"
wait "$first_pid"; check "first concurrent cadence completes" 0 $?
check "the daily audit runs under the run lock" "held" "$(cat "$AUDITS")"
rm -rf "$P/scripts/audits"
unset STUB_GATE
check "overlapping cadence files one persisting WARN ticket" 1 "$(jira_n create)"
: > "$STUB_WHERE"
run_cad; check "cadence releases its lock after completion" 0 $?
check "subsequent cadence actually invokes the doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
check "subsequent cadence does not re-file the ticket" 1 "$(jira_n create)"
kill_cad; check "killed cadence exits with SIGKILL status" 137 $?
: > "$STUB_WHERE"
run_cad; check "cadence can run after a killed holder" 0 $?
check "cadence after a killed holder invokes the doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
: > "$STUB_WHERE"
PATH="$W/no-flock-bin" run_cad; check "Perl flock fallback completes a cadence pass" 0 $?
check "Perl flock fallback actually invokes the doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
PATH="$W/no-flock-bin" kill_cad; check "killed Perl-lock holder exits with SIGKILL status" 137 $?
: > "$STUB_WHERE"
run_cad; check "cadence can run after a killed Perl-lock holder" 0 $?
check "cadence after a killed Perl-lock holder invokes the doctor" 1 "$(wc -l < "$STUB_WHERE" | tr -d ' ')"
unset DOCTORCAD_JIRA_CMD

SEG_STATE="$W/segstate"; mkdir -p "$SEG_STATE"
seg() { HIMMEL_DOCTOR_STATE_DIR="$SEG_STATE" HIMMEL_WHERE_ARE_WE=off \
        bash "$REAL_ROOT/scripts/statusline/hud-custom-lines.sh" </dev/null 2>/dev/null; }
check "segment prints nothing when the state file is absent" "" "$(seg)"
echo "fail=2 warn=5" > "$SEG_STATE/counts"
check "segment renders the FAIL/WARN counts" "himmel-doctor  2 FAIL  5 WARN" "$(seg)"
echo "fail=0 warn=0" > "$SEG_STATE/counts"
check "segment prints nothing when the doctor is clean" "" "$(seg)"
echo "garbage" > "$SEG_STATE/counts"
check "segment prints nothing on a malformed state file" "" "$(seg)"

echo "fail=1 warn=12" > "$SEG_STATE/counts"
check "fresh counts show no age" "himmel-doctor  1 FAIL  12 WARN" "$(seg)"
age_file() { perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1]' "$(($(date +%s) - $1))" "$2"; }
age_file 259200 "$SEG_STATE/counts"
check "counts over 24h old show the age in days" "himmel-doctor  1 FAIL  12 WARN (3d old)" "$(seg)"
age_file 108000 "$SEG_STATE/counts"
check "counts 30h old show the age in hours" "himmel-doctor  1 FAIL  12 WARN (30h old)" "$(seg)"
# shellcheck source=doctor-counts.sh
. "$DIR/doctor-counts.sh" 2>/dev/null
WSTATE="$W/wstate/nested"
doctor_counts_write "$WSTATE" 4 7 2>/dev/null
check "shared writer writes fail=/warn=" "fail=4 warn=7" "$(cat "$WSTATE/counts" 2>/dev/null)"
check "shared writer leaves no tmp file" "counts" "$(ls "$WSTATE" 2>/dev/null)"

cat > "$W/crontab" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then cat "$FAKE_CRON" 2>/dev/null || { echo "no crontab for t" >&2; exit 1; }
else cat > "$FAKE_CRON"; fi
SH
chmod +x "$W/crontab"
export FAKE_CRON="$W/cron.tab" DOCTORCAD_CRONTAB="$W/crontab" DOCTORCAD_RUNNER_DIR="$W/runner"
bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1; check "arm exits 0" 0 $?
grep -qx 1 < <(grep -c 'HIMMEL-Doctor' "$FAKE_CRON") && pass "arm writes one crontab entry" || fail "arm writes one crontab entry"
bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1; check "re-arm without --force is refused (rc 3)" 3 $?
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in ARMED*) pass "status reports ARMED" ;; *) fail "status reports ARMED ($st)" ;; esac
case "$st" in *DUPLICATE*) fail "a single entry is not flagged duplicate" ;; *) pass "a single entry is not flagged duplicate" ;; esac
case "$st" in *"run log    $W/runner/doctor-cadence.log (absent"*) pass "status says the run log is absent before the runner has run" ;; *) fail "status says the run log is absent before the runner has run ($st)" ;; esac
cp "$FAKE_CRON" "$FAKE_CRON.single"
grep -F '# HIMMEL-Doctor' "$FAKE_CRON.single" | head -1 >> "$FAKE_CRON"
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *'[DUPLICATE: 2 cron entries]'*) pass "a doubled entry is flagged with its count" ;; *) fail "a doubled entry is flagged with its count ($st)" ;; esac
check "a doubled entry prints one ARMED line" 1 "$(printf '%s\n' "$st" | grep -c '^ARMED')"
sed 's/^/#paused# /' "$FAKE_CRON.single" > "$FAKE_CRON"
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in "not armed  HIMMEL-Doctor"*) pass "a commented-out entry reads as not armed" ;; *) fail "a commented-out entry reads as not armed ($st)" ;; esac
bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1; check "arm without --force does not switch a commented-out entry back on (rc 3)" 3 $?
cp "$FAKE_CRON.single" "$FAKE_CRON"
doctor_out "" ""
"$W/runner/doctor-cadence.sh" >/dev/null 2>&1; check "the generated runner exits 0 on a clean doctor" 0 $?
check "the runner stamps the exit code as the log's last line" "[exit rc=0]" "$(tail -n 1 "$W/runner/doctor-cadence.log")"
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *"run log    $W/runner/doctor-cadence.log (last write: "*) pass "status names the run log and its last write" ;; *) fail "status names the run log and its last write ($st)" ;; esac
case "$st" in *'last line: [exit rc=0]'*) pass "status shows the run log's last line" ;; *) fail "status shows the run log's last line ($st)" ;; esac
case "$st" in *'last run   '*) pass "status keeps the doctor's own last-run line" ;; *) fail "status keeps the doctor's own last-run line ($st)" ;; esac
bash "$P/scripts/doctor-cadence.sh" disarm >/dev/null 2>&1; check "disarm exits 0" 0 $?
grep -q 'HIMMEL-Doctor' "$FAKE_CRON"; rc=$?
check "disarm removes the entry (grep: 1 = absent from a readable file)" 1 "$rc"

REAL_STAT="$(command -v stat)"; REAL_DATE="$(command -v date)"
export REAL_STAT REAL_DATE
mkdir -p "$W/bsd-bin"
cat > "$W/bsd-bin/stat" <<'SH'
#!/usr/bin/env bash
case "$1" in
    -c) exit 1 ;;
    -f) [ "$2" = %m ] || exit 1
        "$REAL_STAT" -c %Y "$3" 2>/dev/null || "$REAL_STAT" -f %m "$3" ;;
    *) exit 1 ;;
esac
SH
cat > "$W/bsd-bin/date" <<'SH'
#!/usr/bin/env bash
case "$1" in
    -d) exit 1 ;;
    -r) case "$2" in ''|*[!0-9]*) exit 1 ;; esac
        "$REAL_DATE" -d "@$2" "$3" 2>/dev/null || "$REAL_DATE" -r "$2" "$3" ;;
    *) "$REAL_DATE" "$@" ;;
esac
SH
chmod +x "$W/bsd-bin/stat" "$W/bsd-bin/date"
perl -e 'utime 172800, 172800, $ARGV[0]' "$STATE/counts"
st="$(TZ=UTC bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *'(1970-01-03 00:00)'*) pass "native status renders counts mtime" ;; *) fail "native status renders counts mtime ($st)" ;; esac
st="$(PATH="$W/bsd-bin:$PATH" TZ=UTC bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *'(1970-01-03 00:00)'*) pass "BSD status renders counts mtime" ;; *) fail "BSD status renders counts mtime ($st)" ;; esac
check "BSD stat keeps the HUD counts age" "himmel-doctor  1 FAIL  12 WARN (30h old)" "$(PATH="$W/bsd-bin:$PATH" seg)"

if [ -n "$_TIMEOUT_BIN" ]; then
    "$_TIMEOUT_BIN" 5 bash "$P/scripts/doctor-cadence.sh" arm --time >/dev/null 2>&1; rc=$?
    check "arm --time with no value fails fast (no hang)" 1 "$rc"
else
    echo "SKIP arm --time hang guard: no GNU timeout/gtimeout"
fi
SP="$W/run ner"
DOCTORCAD_RUNNER_DIR="$SP" bash "$P/scripts/doctor-cadence.sh" arm --force >/dev/null 2>&1
grep -qF "\"$SP/doctor-cadence.sh\"" "$FAKE_CRON" && pass "runner path with a space is quoted in the crontab line" || fail "runner path with a space is quoted in the crontab line"
DOCTORCAD_RUNNER_DIR="$SP" bash "$P/scripts/doctor-cadence.sh" disarm >/dev/null 2>&1
printf '0 1 * * * keepme\n' > "$FAKE_CRON"
cat > "$W/crontab-broken" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then echo "crontab: temporary read failure" >&2; exit 1; fi
cat > "$FAKE_CRON"
SH
chmod +x "$W/crontab-broken"
DOCTORCAD_CRONTAB="$W/crontab-broken" bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ] && grep -q keepme "$FAKE_CRON"; then pass "a failed crontab read does not overwrite existing jobs"; else fail "a failed crontab read does not overwrite existing jobs (rc=$rc)"; fi

printf '0 1 * * * keepme\n' > "$FAKE_CRON"
: > "$W/notadir"
DOCTORCAD_RUNNER_DIR="$W/notadir/sub" bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1; rc=$?
grep -q 'HIMMEL-Doctor' "$FAKE_CRON"; grep_rc=$?
if [ "$rc" -ne 0 ] && [ "$grep_rc" -eq 1 ]; then pass "an unwritable runner dir fails arm without installing the crontab"; else fail "an unwritable runner dir fails arm without installing the crontab (rc=$rc, grep=$grep_rc)"; fi
DOCTORCAD_RUNNER_DIR="$W/runner2" bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1
grep -qx '#!/usr/bin/env bash' < <(head -1 "$W/runner2/doctor-cadence.sh") && pass "the runner uses a bash shebang" || fail "the runner uses a bash shebang"

PCT="$W/100%/run"
DOCTORCAD_RUNNER_DIR="$PCT" bash "$P/scripts/doctor-cadence.sh" arm --force >/dev/null 2>&1
grep -qF "\"$W/100\\%/run/doctor-cadence.sh\"" "$FAKE_CRON" && pass "a % in the runner path is escaped in the crontab line" || fail "a % in the runner path is escaped in the crontab line"
DOCTORCAD_RUNNER_DIR="$PCT" bash "$P/scripts/doctor-cadence.sh" disarm >/dev/null 2>&1

export W
cat > "$W/slowcron" <<'SH'
#!/usr/bin/env bash
[ "${1:-}" = "-l" ] && sleep 0.4
exec "$W/crontab" "$@"
SH
chmod +x "$W/slowcron"
printf '0 1 * * * keepme\n' > "$FAKE_CRON"
DOCTORCAD_CRONTAB="$W/slowcron" bash "$P/scripts/doctor-cadence.sh" arm >/dev/null 2>&1 & p1=$!
SECURITY_AUDIT_CRONTAB="$W/slowcron" SECURITY_AUDIT_RUNNER_DIR="$W/sa-runner" \
    bash "$REAL_ROOT/scripts/security/security-audit-cadence.sh" arm >/dev/null 2>&1 & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
check "concurrent arms both exit 0" "0 0" "$r1 $r2"
check "concurrent arms keep the doctor entry" 1 "$(grep -c '# HIMMEL-Doctor' "$FAKE_CRON")"
check "concurrent arms keep the security-audit entry" 1 "$(grep -c '# HIMMEL-SecurityAudit' "$FAKE_CRON")"
check "concurrent arms keep the unrelated job" 1 "$(grep -c 'keepme' "$FAKE_CRON")"

HOLDS_PY="$P/scripts/handover/chief-kit/holds.py"; mkdir -p "$(dirname "$HOLDS_PY")"
cat > "$HOLDS_PY" <<'PY'
import os, sys, time
repo = sys.argv[sys.argv.index('--repo') + 1]
if sys.argv[1] == 'repo-gone':
    if os.environ.get('GC_STUB_PROBE_LOG'):
        open(os.environ['GC_STUB_PROBE_LOG'], 'a').write('probe %s\n' % repo)
    time.sleep(float(os.environ.get('GC_STUB_PROBE_SLEEP', '0')))
    sys.exit(1 if os.path.lexists(repo) else 0)
log = os.environ['GC_STUB_LOG']
open(log, 'a').write('gc %s\n' % repo)
n = sum(1 for l in open(log) if l.rstrip('\n') == 'gc %s' % repo)
time.sleep(float(os.environ.get('GC_STUB_SLEEP', '0')))
mode = os.environ.get('GC_STUB_MODE', 'complete')
if mode == 'fail':
    sys.exit(1)
if mode == 'busy' or repo == os.environ.get('GC_STUB_BUSY_REPO'):
    print('gc busy: another pass holds this register')
elif mode == 'partial' or (mode == 'partial2' and n < 3):
    print('gc visited=1 removed=0 rows=9 cycle=partial')
else:
    print('gc visited=1 removed=0 rows=9 cycle=complete')
PY
HREG="$HOME/.himmel/state/holds"
esc_w() { local s="${1//%/%25}"; printf '%s' "${s//\//%2F}"; }
GC_LOG="$W/gc.log"; export GC_STUB_LOG="$GC_LOG"
gc_reset() { rm -rf "$HREG" "$STATE"; : > "$GC_LOG"; mkdir -p "$HREG"; }
gc_reg() { local r; for r in "$@"; do mkdir -p "$r" "$HREG/$(esc_w "$r")"; done; }
gc_calls() { grep -c '^gc ' "$GC_LOG" || true; }
age_files() {
    local s="$1"; shift
    python3 -I -c 'import os, sys, time
t = time.time() - int(sys.argv[1])
for f in sys.argv[2:]:
    os.utime(f, (t, t))
    if os.path.getmtime(f) > t + 60:
        sys.exit("back-dating did not take: " + f)' "$s" "$@" || fail "back-dating $* by $s s took"
}
doctor_out "" ""

gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$P"; mkdir -p "$HREG/$(esc_w "$W/hr-gone")"
run_cad_ok "a run with registers"
check "gc runs on each register of an existing repo, the primary's first, then the doctor" "gc $P
gc $W/hr-live
gc $W/hr-live2
doctor" "$(cat "$GC_LOG")"
[ -s "$STATE/holds-gc.log" ] && pass "the pass leaves a run log in the state dir" || fail "the pass leaves a run log in the state dir"

gc_reset; gc_reg "$P"
GC_STUB_MODE=partial2 run_cad_ok "a run with a register needing 3 passes"
check "passes repeat while the cycle is partial and stop at complete" 3 "$(gc_calls)"
gc_reset; gc_reg "$P"
GC_STUB_MODE=partial DOCTORCAD_HOLDS_GC_PASSES=4 run_cad_ok "a run with an endless register"
check "the pass count per register is capped" 4 "$(gc_calls)"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=1 served=1 starved=0 partial=1 failed=0 passes=4") pass "a pass-capped register remains partial in the run summary" ;; *) fail "a pass-capped register remains partial in the run summary ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
gc_reset; gc_reg "$P"
GC_STUB_MODE=busy run_cad_ok "a run whose register is busy"
check "a busy answer ends the register's passes at once" 1 "$(gc_calls)"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=1 served=0 starved=1 partial=0 failed=0 passes=1") pass "a busy register is starved in the run summary, not served" ;; *) fail "a busy register is starved in the run summary, not served ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
check "a register that answered busy is named for the next run" "$P" "$(cat "$STATE/holds-gc.next" 2>/dev/null)"
gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$P"
GC_STUB_BUSY_REPO="$W/hr-live" run_cad_ok "a run where one of three registers is busy"
check "the busy register does not stop the others: each still gets its pass" "gc $P
gc $W/hr-live
gc $W/hr-live2
doctor" "$(cat "$GC_LOG")"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=3 served=2 starved=1 partial=0 failed=0 passes=3") pass "two served and one starved when one register is busy" ;; *) fail "two served and one starved when one register is busy ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
: > "$GC_LOG"
run_cad_ok "the next run after a busy register"
check "the register that answered busy is retried first by the next run" "gc $W/hr-live" "$(grep '^gc ' "$GC_LOG" | head -n 1)"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=3 served=3 starved=0 partial=0 failed=0 passes=3") pass "the retried register is served once it answers" ;; *) fail "the retried register is served once it answers ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
check "a clean run leaves no retry mark" "no" "$([ -e "$STATE/holds-gc.next" ] && echo yes || echo no)"
gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$P"
GC_STUB_MODE=partial DOCTORCAD_HOLDS_GC_PASSES=2 run_cad_ok "a run with three endless registers"
check "passes go round the registers (one each, then a second each), not all of them to the first" "gc $P
gc $W/hr-live
gc $W/hr-live2
gc $P
gc $W/hr-live
gc $W/hr-live2
doctor" "$(cat "$GC_LOG")"
gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$P"
GC_STUB_MODE=partial GC_STUB_SLEEP=2.5 DOCTORCAD_HOLDS_GC_BUDGET=4 run_cad_ok "a run whose passes outlast the budget"
check "a budget that covers two passes gives two registers one pass each, not the primary two" "gc $P
gc $W/hr-live
doctor" "$(cat "$GC_LOG")"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=3 served=2 starved=1 partial=2 failed=0 passes=2") pass "the run summary names the starved register count" ;; *) fail "the run summary names the starved register count ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
: > "$GC_LOG"
GC_STUB_MODE=partial GC_STUB_SLEEP=2.5 DOCTORCAD_HOLDS_GC_BUDGET=4 run_cad_ok "the next run after a starved register"
check "the register the last run starved is served first by the next" "gc $W/hr-live2" "$(grep '^gc ' "$GC_LOG" | head -n 1)"
gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$P"
GC_STUB_MODE=partial GC_STUB_SLEEP=2 DOCTORCAD_HOLDS_GC_BUDGET=8 run_cad_ok "a run with a budget for four passes over three registers"
check "four passes over three registers: one each, then the primary again" "gc $P
gc $W/hr-live
gc $W/hr-live2
gc $P
doctor" "$(cat "$GC_LOG")"
: > "$GC_LOG"
GC_STUB_MODE=partial GC_STUB_SLEEP=2 DOCTORCAD_HOLDS_GC_BUDGET=8 run_cad_ok "the next run with the same budget"
check "the next run starts at the register the budget stopped at, so the extra pass is not always the primary's" "gc $W/hr-live" "$(grep '^gc ' "$GC_LOG" | head -n 1)"
gc_reset; gc_reg "$W/hr-live" "$P"
GC_STUB_MODE=partial DOCTORCAD_HOLDS_GC_BUDGET=0 run_cad_ok "a run whose budget is smaller than one pass"
check "a budget below one pass still runs one pass, so progress never stops" "gc $P
doctor" "$(cat "$GC_LOG")"
: > "$GC_LOG"
GC_STUB_MODE=partial DOCTORCAD_HOLDS_GC_BUDGET=0 run_cad_ok "the next run with no budget"
check "... and the register it left out goes first on the next run" "gc $W/hr-live
doctor" "$(cat "$GC_LOG")"
gc_reset; gc_reg "$P"
GC_STUB_MODE=partial DOCTORCAD_HOLDS_GC_PASSES=2 DOCTORCAD_HOLDS_GC_BUDGET=08 run_cad_ok "a run whose budget is 08"
check "a budget of 08 does not abort the pass: the register gets its passes" 2 "$(gc_calls)"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=1 served=1 starved=0 partial=1 failed=0 passes=2") pass "a budget of 08 still ends in the run summary" ;; *) fail "a budget of 08 still ends in the run summary ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
gc_reset; gc_reg "$W/hr-live" "$W/hr-live2" "$W/hr-live3" "$P"
PROBE_LOG="$W/probe.log"; : > "$PROBE_LOG"
GC_STUB_PROBE_LOG="$PROBE_LOG" GC_STUB_PROBE_SLEEP=1.2 DOCTORCAD_HOLDS_GC_BUDGET=1 run_cad_ok "a run whose repo-gone probes outlast the budget"
check "no repo-gone probe starts once the budget is spent (the first probe used it)" 1 "$(grep -c '^probe ' "$PROBE_LOG" || true)"
check "the first pass still runs when the probes used the budget" 1 "$(gc_calls)"
check "a register the budget left unprobed is not called gone" 0 "$(grep -c 'the repo is gone' "$STATE/holds-gc.log" || true)"
gc_reset; gc_reg "$P"
GC_STUB_MODE=fail run_cad_ok "a run whose gc fails"
check "a failing gc never fails the run: the doctor still ran" "gc $P
doctor" "$(cat "$GC_LOG")"
gc_reset
run_cad_ok "a run with no holds register"
check "no register: no gc call, the doctor still ran" "doctor" "$(cat "$GC_LOG")"

gc_reset; gc_reg "$P"; : > "$STUB_WHERE"; rm -f "$W/ovl.release"
STUB_GATE="$W/ovl.release" run_cad &
OVL=$!
n=0; while [ ! -s "$STUB_WHERE" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n + 1)); done
run_cad
check "a run that finds the lock held runs no second gc" 1 "$(gc_calls)"
touch "$W/ovl.release"; wait "$OVL"; check "the run that held the lock exits 0" 0 "$?"

gc_reset; gc_reg "$P"; mv "$HOLDS_PY" "$HOLDS_PY.off"
run_cad_ok "a run whose primary has no holds.py"
check "no holds.py: no gc call, the doctor still ran" "doctor" "$(cat "$GC_LOG")"
mv "$HOLDS_PY.off" "$HOLDS_PY"

gc_reset; gc_reg "$P"
run_cad_ok "a run for the status line"
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *"holds gc"*"run registers=1 served=1 starved=0 partial=0 failed=0 passes=1"*) pass "status shows this run's summary stamp, not the last pass line" ;; *) fail "status shows this run's summary stamp ($st)" ;; esac
case "$(cat "$STATE/holds-gc.log")" in *"gc $P: gc visited="*"run registers=1"*) pass "the log keeps the pass line above the summary" ;; *) fail "the log keeps the pass line above the summary ($(cat "$STATE/holds-gc.log"))" ;; esac
gc_reset; gc_reg "$W/hr-live" "$P"
GC_STUB_MODE=fail run_cad_ok "a run whose gc fails everywhere"
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=2 served=2 starved=0 partial=0 failed=2 passes=2") pass "a failure of any register shows in the summary" ;; *) fail "a failure of any register shows in the summary ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
gc_reset; gc_reg "$P"; mv "$HOLDS_PY" "$HOLDS_PY.off"
mkdir -p "$STATE"; printf '2020-01-01T00:00:00 gc /old/repo: gc visited=1 cycle=complete\n' > "$STATE/holds-gc.log"
run_cad_ok "a run with a stale log and no holds.py"
case "$(cat "$STATE/holds-gc.log")" in *"/old/repo"*) fail "a stale pass line survives an early return" ;; *"skipped: no holds.py"*) pass "an early return replaces the stale log with its own stamp" ;; *) fail "an early return stamps the log ($(cat "$STATE/holds-gc.log"))" ;; esac
mv "$HOLDS_PY.off" "$HOLDS_PY"
rm -f "$STATE/holds-gc.log"
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *"holds gc"*"no pass recorded"*) pass "status says so when no pass is recorded" ;; *) fail "status says so when no pass is recorded ($st)" ;; esac

cat > "$HOLDS_PY" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location('holds_real', os.environ['REAL_HOLDS'])
h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.BOX = 1.0
sys.exit(h.main(sys.argv[1:]))
PY
export REAL_HOLDS="$DIR/handover/chief-kit/holds.py"
# shellcheck disable=SC2016  # the stub's $3 stays literal
printf '#!/usr/bin/env bash\nsleep 0.4\ncase "$3" in 7*) echo OPEN ;; *) echo MERGED ;; esac\n' > "$W/gh-prog"; chmod +x "$W/gh-prog"
gc_reset; HPROG="$W/hr-prog"; gc_reg "$HPROG"; git -C "$HPROG" init -q
for i in 1 2 3 4 5 6; do printf 'PROJ-970%s\tlab\t\tpr\t700%s\n' "$i" "$i" > "$HREG/$(esc_w "$HPROG")/scripts%2Fa$i.sh"; done
for i in 1 2; do printf 'PROJ-979%s\tlab\t\tpr\t800%s\n' "$i" "$i" > "$HREG/$(esc_w "$HPROG")/scripts%2Fz$i.sh"; done
age_files 7200 "$HREG/$(esc_w "$HPROG")"/*
runs=0
while [ "$runs" -lt 8 ] && [ -e "$HREG/$(esc_w "$HPROG")/scripts%2Fz2.sh" ]; do
    HOLDS_GH="$W/gh-prog" DOCTORCAD_HOLDS_GC_PASSES=1 run_cad; runs=$((runs + 1))
done
check "one boxed pass per run prunes the dead rows behind a slow alive prefix within 8 runs" none "$([ -e "$HREG/$(esc_w "$HPROG")/scripts%2Fz2.sh" ] && echo row || echo none)"
check "... and more than one run was needed (the register was bigger than a box)" yes "$([ "$runs" -gt 1 ] && echo yes || echo no)"
check "... and the alive rows are all still there" 6 "$(find "$HREG/$(esc_w "$HPROG")" -type f -name 'scripts%2Fa*' | grep -c . || true)"
mkdir -p "$HREG/$(esc_w "$W/hr-removed")"
: > "$STATE/holds-gc.log"
run_cad
case "$(cat "$STATE/holds-gc.log")" in *"gc $W/hr-removed"*) fail "the cadence swept the register of a removed repo" ;; *"skip $W/hr-removed: the repo is gone"*) pass "the register of a removed repo is not swept, and the log says why" ;; *) fail "the removed repo's register is neither swept nor named as skipped ($(cat "$STATE/holds-gc.log"))" ;; esac
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$W/hr-locked/under" "$HREG/$(esc_w "$W/hr-locked/under")"; chmod 000 "$W/hr-locked"
    run_cad
    chmod 700 "$W/hr-locked"
    case "$(cat "$STATE/holds-gc.log")" in *"gc $W/hr-locked/under: gc "*) pass "a register behind an unsearchable directory is still swept (not proven removed)" ;; *) fail "a register behind an unsearchable directory is still swept ($(cat "$STATE/holds-gc.log"))" ;; esac
    rm -rf "$W/hr-locked"
else
    echo "SKIP the unsearchable-parent sweep (root searches any directory)"
fi
printf '#!/usr/bin/env bash\necho "sweep: no held locks"\n' > "$W/ql-none"; chmod +x "$W/ql-none"
gc_reset; HAGE="$W/hr-aged"; HAGE2="$W/hr-aged2"; HAGEH="$W/hr-aged-h"
gc_reg "$HAGE" "$HAGE2"; git -C "$HAGE" init -q; git -C "$HAGE2" init -q
mkdir -p "$HAGEH/u/r"
printf '# resume\n- 10:00 PARKED-BANK stopped for takeover\n' > "$HAGEH/u/r/PROJ-9811-N1-RESUME.md"
printf '# resume\n- 10:00 WRAPPED — done\n' > "$HAGEH/u/r/PROJ-9812-N1-RESUME.md"
printf '# resume\n- 10:00 PARKED-BANK stopped for takeover\n' > "$HAGEH/u/r/PROJ-9813-N1-RESUME.md"
printf '# resume\n- 10:00 PARKED-BANK stopped for takeover\n' > "$HAGEH/u/r/PROJ-9814-N1-RESUME.md"
age_files 108000 "$HAGEH/u/r/PROJ-9811-N1-RESUME.md" "$HAGEH/u/r/PROJ-9812-N1-RESUME.md" "$HAGEH/u/r/PROJ-9814-N1-RESUME.md"
for i in 1 2 3; do printf 'PROJ-981%s\tlab\t%s\tbrief\t\n' "$i" "$HAGEH/u/r/PROJ-981$i-N1-RESUME.md" > "$HREG/$(esc_w "$HAGE")/scripts%2Fag$i.sh"; done
printf 'PROJ-9814\tlab\t%s\tbrief\t\n' "$HAGEH/u/r/PROJ-9814-N1-RESUME.md" > "$HREG/$(esc_w "$HAGE2")/scripts%2Fag4.sh"
age_files 7200 "$HREG"/*/*
agr() { [ -e "$HREG/$(esc_w "$1")/scripts%2F$2.sh" ] && echo row || echo none; }
HANDOVER_DIR="$HAGEH" HOLDS_QUEUE_LOCK="$W/ql-none" run_cad_ok "a run over registers with parked workers"
check "a scheduled pass keeps a row whose only sign of death is an unwrapped RESUME doc past 24 hours" row "$(agr "$HAGE" ag1)"
check "... and keeps the same kind of row in a second register" row "$(agr "$HAGE2" ag4)"
check "... and keeps a row whose unwrapped RESUME doc is fresh" row "$(agr "$HAGE" ag3)"
check "... and still removes a row whose RESUME doc is WRAPPED" none "$(agr "$HAGE" ag2)"
case "$(cat "$STATE/holds-gc.log")" in *"gc $HAGE: gc visited=3 removed=1 cut=0 rows=3 cycle=complete waiting=1"*) pass "the pass line counts the rows kept for a decision" ;; *) fail "the pass line counts the rows kept for a decision ($(cat "$STATE/holds-gc.log"))" ;; esac
case "$(tail -n 1 "$STATE/holds-gc.log")" in *"run registers=2 served=2 starved=0 partial=0 failed=0 passes=2 waiting=2") pass "the run summary adds the rows that wait, over every register" ;; *) fail "the run summary adds the rows that wait ($(tail -n 1 "$STATE/holds-gc.log"))" ;; esac
st="$(bash "$P/scripts/doctor-cadence.sh" status 2>&1)"
case "$st" in *"holds gc"*"passes=2 waiting=2"*) pass "status shows the count of rows that wait" ;; *) fail "status shows the count of rows that wait ($st)" ;; esac
unset GC_STUB_LOG

mkdir -p "$P/scripts/proof"
export PROOF_CALLS="$W/proof.calls"
: > "$PROOF_CALLS"
cat > "$P/scripts/proof/run.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$0" >> "$PROOF_CALLS"
exit 1
SH
run_cad_ok "a run whose proof runner exits 1"
check "a run calls the primary checkout's proof runner once" "$P/scripts/proof/run.sh" "$(cat "$PROOF_CALLS")"

WT_SH="$P/scripts/worktree.sh"; export GC_STUB_LOG="$GC_LOG"
cat > "$WT_SH" <<'SH'
#!/usr/bin/env bash
echo "wt $*" >> "$GC_STUB_LOG"
echo "pruned something"
exit "${WT_STUB_RC:-0}"
SH
gc_reset
run_cad_ok "a run with worktree.sh present"
check "the run prunes once, with the prune verb, --apply and a time budget only, before the doctor" "wt prune --apply --time-budget 240
doctor" "$(cat "$GC_LOG")"
case "$(cat "$STATE/worktree-prune.log")" in *"rc 0"*"pruned something"*) pass "the prune log keeps the rc and the output" ;; *) fail "the prune log keeps the rc and the output ($(cat "$STATE/worktree-prune.log" 2>/dev/null))" ;; esac
gc_reset
DOCTORCAD_WORKTREE_PRUNE_BUDGET=50 run_cad_ok "a run with a set prune budget"
check "the prune budget is env-tunable" "wt prune --apply --time-budget 50
doctor" "$(cat "$GC_LOG")"
gc_reset
WT_STUB_RC=3 run_cad_ok "a run whose prune fails"
check "a failing prune never fails the run: the doctor still ran" "wt prune --apply --time-budget 240
doctor" "$(cat "$GC_LOG")"
case "$(cat "$STATE/worktree-prune.log")" in *"rc 3"*) pass "a failing prune is logged with its rc" ;; *) fail "a failing prune is logged with its rc ($(cat "$STATE/worktree-prune.log" 2>/dev/null))" ;; esac
gc_reset
DOCTORCAD_WORKTREE_PRUNE=off run_cad_ok "a run with the prune turned off"
check "DOCTORCAD_WORKTREE_PRUNE=off skips the prune" "doctor" "$(cat "$GC_LOG")"
mkdir -p "$HOME/.himmel"
printf '%s\n' '{"policy":{"DOCTORCAD_WORKTREE_PRUNE":"off"}}' > "$HOME/.himmel/config.json"
gc_reset
run_cad_ok "a run on a computer whose config turns the prune off"
check "the config switch skips the prune with no env set" "doctor" "$(cat "$GC_LOG")"
gc_reset
DOCTORCAD_WORKTREE_PRUNE=on run_cad_ok "a run whose env says on against the config"
check "the env cannot lift the config switch" "doctor" "$(cat "$GC_LOG")"
printf '{' > "$HOME/.himmel/config.json"
gc_reset
run_cad_ok "a run whose config cannot be read"
check "an unreadable config skips the prune" "doctor" "$(cat "$GC_LOG")"
rm -f "$HOME/.himmel/config.json"
gc_reset
mv "$WT_SH" "$WT_SH.off"
run_cad_ok "a run whose primary has no worktree.sh"
check "no worktree.sh: no prune call, the doctor still ran" "doctor" "$(cat "$GC_LOG")"
rm -f "$WT_SH.off"

gc_reset
mkdir -p "$P/scripts/state"
printf 'if (process.argv[3] === "findings") console.log("you\\ta-1\\thimmel-doctor: C16-hooks: broken.");\n' > "$P/scripts/state/himmel-state.mjs"
: > "$SENT"
run_cad_ok "a run whose finding is told by its row"
check "the row is told once, not once more by the old way" 1 "$(sent_n)"
CADENCE_ALERT_SEND_CMD=false run_cad
check "a run whose finding reached nobody says so" 1 "$?"
rm -rf "$P/scripts/state"

echo
if [ "$FAILED" -eq 0 ]; then echo "test-doctor-cadence: all passed"; exit 0; fi
echo "test-doctor-cadence: $FAILED failed"; exit 1
