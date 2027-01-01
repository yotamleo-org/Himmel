#!/usr/bin/env bash
# scripts/luna/cadence-alert.sh: a qmd-reindex rc-5 alert quotes the remaining
# hash count and the last provider error from the runner's reindex-state file
# ; an explicit cause wins; any other worker or reason keeps the default.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SINK="$ROOT/scripts/luna/cadence-alert.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "wanted '$2' in '$3'" ;; esac; }
assert_lacks() { case "$3" in *"$2"*) fail "$1" "did not want '$2' in '$3'" ;; *) pass "$1" ;; esac; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cadence-alert.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
cat >"$TMP/sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >"$TMP/sent.msg"
EOF
chmod +x "$TMP/sender.sh"
printf 'ts=2026-10-31T01:05:00Z\nrc=5\nremaining=370\nlast_error=embed: request failed status=503 provider=DeepInfra\nsummary=370 unique hashes still need vectors; last provider error: embed: request failed status=503 provider=DeepInfra\n' >"$TMP/reindex-state"

alert() {
    local arc=0
    rm -f "$TMP/sent.msg"; rm -rf "$TMP/sent"
    CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/sent" CADENCE_ALERT_SEND_CMD="${SENDER:-$TMP/sender.sh}" \
        CADENCE_ALERT_SEND_FAILED_MARK="$TMP/send-failed" CADENCE_ALERT_QMD_STATE="$TMP/${STATE_FILE:-reindex-state}" \
        CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 bash "$SINK" fail "$@" >/dev/null 2>&1 || arc=$?
    [ "$arc" -eq 0 ] || printf 'ALERT-EXIT-%s ' "$arc"
    cat "$TMP/sent.msg" 2>/dev/null || true
}

printf 'ts=2026-10-31T01:05:00Z\nrc=0\nremaining=0\nlast_error=none\nsummary=0 unique hashes still need vectors\n' >"$TMP/clean-state"
summary='370 unique hashes still need vectors; last provider error: embed: request failed status=503 provider=DeepInfra'
for worker in qmd-reindex graphmap-luna; do
    for reason in rc-5 rc-3; do
        for state in reindex-state clean-state absent; do
            for args in none log cause; do
                set -- "$worker" "$reason"
                want="unknown, see log"
                [ "$worker:$reason:$state" != qmd-reindex:rc-5:reindex-state ] || want="$summary"
                [ "$args" = none ] || set -- "$@" /tmp/q.log
                [ "$args" != cause ] || { set -- "$@" "my own cause"; want="my own cause"; }
                msg=$(STATE_FILE=$state alert "$@")
                assert_has "A1 cause of $worker $reason with $state, given $args" "|$worker: $reason. Cause: $want. Do: " "|$msg"
            done
        done
    done
done

cat >"$TMP/slow-sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$TMP/slow.msgs"
echo "\$PPID \$\$" >"$TMP/slow.pids"
i=0
while [ ! -e "$TMP/slow.go" ] && [ "\$i" -lt 200 ]; do sleep 0.1; i=\$((i + 1)); done
[ ! -e "$TMP/slow.fail" ]
EOF
chmod +x "$TMP/slow-sender.sh"
slow_alert() {
    CADENCE_ALERT_FILE=/dev/null CADENCE_ALERT_DEDUPE_DIR="$TMP/slow-sent" CADENCE_ALERT_SEND_CMD="$TMP/slow-sender.sh" \
        CADENCE_ALERT_SEND_FAILED_MARK="$TMP/send-failed" bash "$SINK" fail api-credit "lapses on a day" log cause todo >/dev/null 2>&1
}
slow_msgs() { grep -c . "$TMP/slow.msgs"; }
slow_wait() { local i=0; while [ "$(slow_msgs)" -lt "$1" ] || [ ! -s "$TMP/slow.pids" ]; do [ "$i" -lt 100 ] || return 1; sleep 0.1; i=$((i + 1)); done; }
slow_start() { rm -rf "$TMP/slow-sent" "$TMP/slow.go" "$TMP/slow.fail" "$TMP/slow.pids"; : >"$TMP/slow.msgs"
    CADENCE_ALERT_FILE=/dev/null CADENCE_ALERT_DEDUPE_DIR="$TMP/slow-sent" CADENCE_ALERT_SEND_CMD="$TMP/slow-sender.sh" \
        CADENCE_ALERT_SEND_FAILED_MARK="$TMP/send-failed" bash "$SINK" fail api-credit "lapses on a day" log cause todo >/dev/null 2>&1 & slow_pid=$!
    slow_wait 1
}

slow_start
slow_alert & slow_second=$!
sleep 1
assert_has "A2 no run is marked as sent before its delivery" "marked=0" "marked=$(find "$TMP/slow-sent" -name 'api-credit.*' | wc -l | tr -d ' ')"
: >"$TMP/slow.go"; wait "$slow_pid" "$slow_second"
assert_has "A2 two runs at the same moment send one alert" "|1|" "|$(slow_msgs)|"

slow_start; : >"$TMP/slow.fail"; : >"$TMP/slow.go"; wait "$slow_pid"
rm -f "$TMP/slow.fail"; slow_alert; slow_alert
assert_has "A2 a failed send is tried again, a good one is not" "|2|" "|$(slow_msgs)|"

slow_start; kill -9 "$slow_pid"; wait "$slow_pid" 2>/dev/null
slow_alert & slow_second=$!
sleep 1
assert_has "A2 a run killed while its sender still works: the next run starts no second send" "|1|" "|$(slow_msgs)|"
: >"$TMP/slow.go"; wait "$slow_second"
assert_has "A2 and what that sender delivered is not sent again" "|1|" "|$(slow_msgs)|"

slow_start; read -r slow_parent slow_sender <"$TMP/slow.pids"
kill -9 "$slow_pid" "$slow_parent" "$slow_sender" 2>/dev/null; wait "$slow_pid" 2>/dev/null
: >"$TMP/slow.go"; slow_alert
assert_has "A2 a run killed together with its sender does not lose the alert" "|2|" "|$(slow_msgs)|"
slow_alert
assert_has "A2 the run after that sends nothing" "|2|" "|$(slow_msgs)|"

slow_start; read -r slow_parent slow_sender <"$TMP/slow.pids"
kill -TERM "$slow_pid" "$slow_parent"; sleep 0.5; : >"$TMP/slow.go"; wait "$slow_pid" 2>/dev/null
slow_alert
assert_has "A2 a run told to stop during its delivery still records it" "|1|" "|$(slow_msgs)|"

cat >"$TMP/bad-sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >"$TMP/sent.msg"
exit 1
EOF
chmod +x "$TMP/bad-sender.sh"

printf '#!/usr/bin/env bash\nexit 77\n' >"$TMP/refused-sender.sh"
chmod +x "$TMP/refused-sender.sh"
sent_files() { find "$TMP/sent" -type f 2>/dev/null | wc -l | tr -d ' '; }
rm -f "$TMP/send-failed"
msg=$(SENDER="$TMP/refused-sender.sh" alert worker-a rc-1 /tmp/q.log)
assert_has "A9 a refused send still reads as not delivered to a caller that must retry" "ALERT-EXIT-1" "$msg"
assert_has "A9b a refused send leaves no dedupe sentinel" "sentinels=0" "sentinels=$(sent_files)"
assert_has "A9c a refused send writes no send-failed marker" "mark=no" "mark=$([ -e "$TMP/send-failed" ] && echo yes || echo no)"
SENDER="$TMP/bad-sender.sh" alert worker-a rc-1 /tmp/q.log >/dev/null
SENDER="$TMP/refused-sender.sh" alert worker-a rc-1 /tmp/q.log >/dev/null
assert_has "A9d a refused send does not clear a real failure's marker" "mark=yes" "mark=$([ -e "$TMP/send-failed" ] && echo yes || echo no)"
refused_err=$(CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/sent-err" CADENCE_ALERT_SEND_CMD="$TMP/refused-sender.sh" \
    CADENCE_ALERT_SEND_FAILED_MARK="$TMP/send-failed" bash "$SINK" fail worker-a rc-1 /tmp/q.log 2>&1)
assert_has "A9e it says refused" "refused by the test guard" "$refused_err"
assert_lacks "A9f it does not say the send failed" "send failed" "$refused_err"
alert worker-a rc-1 /tmp/q.log >/dev/null
assert_has "A9g control: a delivered send writes the sentinel" "sentinels=1" "sentinels=$(sent_files)"
assert_has "A9h control: a delivered send clears the marker" "mark=no" "mark=$([ -e "$TMP/send-failed" ] && echo yes || echo no)"

cat >"$TMP/kind-sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$#" "\${HIMMEL_ALERT_KIND-unset}" "\$1" >"$TMP/sent.msg"
EOF
chmod +x "$TMP/kind-sender.sh"
msg=$(SENDER="$TMP/kind-sender.sh" alert qmd-reindex rc-3 /tmp/q.log)
assert_has "K1 the sender gets HIMMEL_ALERT_KIND=cadence:<worker> and the message as its only argument" "1|cadence:qmd-reindex|qmd-reindex: rc-3." "$msg"
msg=$(SENDER="$TMP/kind-sender.sh" alert 'odd worker.x' rc-3 /tmp/q.log)
assert_has "K2 the kind carries the worker's sentinel slug" "|cadence:odd_worker_x|" "$msg"

if command -v bun >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
    cat >"$TMP/route-sender.sh" <<'EOF'
#!/usr/bin/env bash
if [ -n "${3-}" ]; then exec bun "$ROUTE_TS" reply --kind "$3" "$1" "$2"; fi
exec bun "$ROUTE_TS" reply "$1" "$2"
EOF
    chmod +x "$TMP/route-sender.sh"
    printf '{"allowFrom":["4242"]}\n' >"$TMP/access.json"
    chain() {
        mkdir -p "$TMP/$1/home" "$TMP/$1/mirror"
        env -u TELEGRAM_MONITOR_CHAT_ID -u TELEGRAM_MONITOR_BOT_TOKEN -u CADENCE_ALERT_SEND_CMD -u HIMMEL_ALERT_KIND \
            ROUTE_TS="$ROOT/scripts/telegram/chief-route.ts" BRIDGE_ROOT="$TMP/$1/bridge" HOME="$TMP/$1/home" HIMMEL_TEST_FIXTURE=1 \
            HIMMEL_JIRA_MIRROR="$TMP/$1/mirror" TELEGRAM_ACCESS_PATH="$TMP/access.json" MERGE_BLOCK_ALERT_CMD="$TMP/route-sender.sh" \
            CADENCE_ALERT_FILE="$TMP/$1/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/$1/sent" CADENCE_ALERT_SEND_FAILED_MARK="$TMP/$1/send-failed" \
            CADENCE_ALERT_QMD_STATE="$TMP/absent" bash "$SINK" fail "$2" rc-3 /tmp/q.log >/dev/null 2>&1
    }
    lines() { local n; n="$(grep -c . "$1" 2>/dev/null)"; echo "${n:-0}"; }
    chain r1 qmd-reindex
    assert_has "K3 a monitor-class cadence kind lands in the monitor outbox, kept on the station with the monitoring chat unset" \
        "monitor=1" "monitor=$(lines "$TMP/r1/bridge/monitor/outbox.jsonl")"
    assert_has "K3b its line names the kind" '"kind":"cadence:qmd-reindex"' "$(cat "$TMP/r1/bridge/monitor/outbox.jsonl" 2>/dev/null)"
    assert_has "K3c and it stays off the operator outbox" "operator=0" "operator=$(lines "$TMP/r1/bridge/sessions/__chat__/outbox.jsonl")"
    chain r2 zz-nowhere
    assert_has "K4 control: a cadence kind with no table row still reaches the operator outbox" "operator=1" "operator=$(lines "$TMP/r2/bridge/sessions/__chat__/outbox.jsonl")"
    assert_has "K4b and nothing goes to the monitor outbox" "monitor=0" "monitor=$(lines "$TMP/r2/bridge/monitor/outbox.jsonl")"
else
    echo "SKIP K3-K4: the chain rows need bun and jq"
fi


if command -v jq >/dev/null 2>&1; then
    RC="$TMP/recover"; mkdir -p "$RC"
    printf '{"allowFrom":["4242"]}\n' >"$RC/access.json"
    cat >"$RC/sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$2" >>"$RC/sent.log"
EOF
    chmod +x "$RC/sender.sh"
    recover_run() {
        TELEGRAM_ACCESS_PATH="$RC/access.json" MERGE_BLOCK_ALERT_CMD="$RC/sender.sh" VAULT_STALL_ALERT_STATE="$RC/last" \
            CADENCE_ALERT_SEND_CMD="$ROOT/scripts/luna/vault-stall-alert.sh" CADENCE_ALERT_FILE="$RC/alerts.log" \
            CADENCE_ALERT_DEDUPE_DIR="$RC/sent" CADENCE_ALERT_SEND_FAILED_MARK="$RC/send-failed" bash "$SINK" "$@" >/dev/null 2>&1
    }
    sends() { local n; n="$(grep -c . "$RC/sent.log" 2>/dev/null)"; echo "${n:-0}"; }
    recover_run fail vault-stall "unremediable: gitleaks generic-api-key notes/a.md:9" /tmp/v.log
    recover_run fail vault-stall "unremediable: gitleaks generic-api-key notes/a.md:9" /tmp/v.log
    assert_has "R1 a stall is alerted once while it lasts" "sends=1" "sends=$(sends)"
    recover_run clear vault-stall
    recover_run fail vault-stall "unremediable: gitleaks generic-api-key notes/a.md:9" /tmp/v.log
    assert_has "R2 the same finding after a recovery is alerted again" "sends=2" "sends=$(sends)"
    recover_run clear some-other-worker
    assert_has "R3 another worker's recovery leaves the vault-stall record" "record=yes" "record=$([ -s "$RC/last" ] && echo yes || echo no)"
    recover_run clear vault-stall
    assert_has "R3b the vault-stall recovery removes it" "record=no" "record=$([ -e "$RC/last" ] && echo yes || echo no)"
    if command -v flock >/dev/null 2>&1; then
        exec 8>"$RC/last.lock"
        flock 8
        recover_run clear vault-stall 8>&- &
        clearer=$!
        printf 'in-flight\n' >"$RC/last"
        exec 8>&-
        wait "$clearer"
        assert_has "R4 a recovery waits for a delivery in flight and then removes its record" "record=no" "record=$([ -e "$RC/last" ] && echo yes || echo no)"
    fi
    mkdir -p "$RC/bare/scripts/luna"
    cp "$SINK" "$RC/bare/scripts/luna/"
    printf 'kept\n' >"$RC/last"
    VAULT_STALL_ALERT_STATE="$RC/last" CADENCE_ALERT_DEDUPE_DIR="$RC/sent" bash "$RC/bare/scripts/luna/cadence-alert.sh" clear vault-stall >/dev/null 2>&1
    assert_has "R5 a copy with no lib/prim.sh never removes the record without the lock" "record=yes" "record=$([ -s "$RC/last" ] && echo yes || echo no)"
else
    echo "SKIP R1-R3: the recovery rows need jq"
fi

if command -v node >/dev/null 2>&1; then
    mkdir -p "$TMP/nodb/.himmel/state/cadence-alert-sent"
    : >"$TMP/nodb/.himmel/state/cadence-alert-sent/worker-a.0123456789abcdef"
    nodb_err=$(HOME="$TMP/nodb" env -u CADENCE_ALERT_FILE -u CADENCE_ALERT_DEDUPE_DIR -u CADENCE_ALERT_STREAK_DIR -u HIMMEL_STATE_DB_DIR bash "$SINK" clear worker-a 2>&1)
    nodb_left=$(find "$TMP/nodb/.himmel/state/cadence-alert-sent" -type f 2>/dev/null | wc -l | tr -d ' ')
    assert_has "R6 clear under a throwaway HOME with no state db leaves no marker and no stderr" "left=0 err=|" "left=$nodb_left err=$nodb_err|"
else
    echo "SKIP R6: needs node"
fi

W="$TMP/walk"; mkdir -p "$W"
cat >"$W/sender.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$1" >>"$W/msg"
exit "\$WALK_ANSWER"
EOF
chmod +x "$W/sender.sh"
seed=13437 broken=0 repeats=0 retries=0
streak=(0 0) skip_sent=(0 0) fail_sent=(0 0) undelivered=(0 0) mark=no
pick() { seed=$(((seed * 1103515245 + 12345) % 2147483648)); picked=$((seed / 65536 % $1)); }
for step in $(seq 1 160); do
    pick 2; i=$picked; worker="walk-$i"
    pick 3; case "$picked" in 0) answer=0 ;; 1) answer=1 ;; *) answer=77 ;; esac
    pick 3; case "$picked" in 0) verdict=BANK-STALE ;; 1) verdict=BANK-UNKNOWN ;; *) verdict="" ;; esac
    pick 7; case "$picked" in 0) event=clear ;; 1 | 2) event=fail ;; *) event=skip ;; esac
    want_msg="" want_row=""
    case "$event" in
        clear) set -- clear "$worker"; streak[i]=0 skip_sent[i]=0 fail_sent[i]=0 undelivered[i]=0 ;;
        fail)
            set -- fail "$worker" rc-1 "$TMP/w.log" "it broke"
            want_row="$worker rc-1 $TMP/w.log"
            if [ "${fail_sent[i]}" = 0 ]; then want_msg="$worker: rc-1. Cause: it broke."; else repeats=$((repeats + 1)); fi ;;
        skip)
            set -- skip "$worker" "$verdict" "$TMP/w.log"
            want_row="$worker skipped:${verdict:-<none>} $TMP/w.log"
            streak[i]=$((streak[i] + 1))
            if [ "${streak[i]}" -ge 2 ]; then
                if [ "${skip_sent[i]}" = 0 ]; then want_msg="[CRITICAL] $worker: skipped-in-a-row. Cause: ${verdict:-<none>}, so"; else repeats=$((repeats + 1)); fi
            fi ;;
    esac
    want_rc=0
    if [ -n "$want_msg" ]; then
        [ "${undelivered[i]}" = 0 ] || retries=$((retries + 1))
        if [ "$answer" = 0 ]; then
            if [ "$event" = fail ]; then fail_sent[i]=1; else skip_sent[i]=1; fi
            undelivered[i]=0 mark=no
        else
            want_rc=1 undelivered[i]=1
            [ "$answer" = 77 ] || mark=yes
        fi
    fi
    rm -f "$W/msg" "$W/alerts.log"
    got_rc=0
    WALK_ANSWER=$answer CADENCE_ALERT_FILE="$W/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$W/sent" CADENCE_ALERT_STREAK_DIR="$W/streak" \
        CADENCE_ALERT_SEND_CMD="$W/sender.sh" CADENCE_ALERT_SEND_FAILED_MARK="$W/send-failed" CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 \
        bash "$SINK" "$@" >/dev/null 2>&1 || got_rc=$?
    got_msg="$(cat "$W/msg" 2>/dev/null)"
    got_row="$(cut -d' ' -f2- "$W/alerts.log" 2>/dev/null)"
    got_mark=no; [ ! -e "$W/send-failed" ] || got_mark=yes
    ok=1
    if [ -n "$want_msg" ]; then case "$got_msg" in *$'\n'*) ok=0 ;; "$want_msg"*) ;; *) ok=0 ;; esac; else [ -z "$got_msg" ] || ok=0; fi
    [ "$got_row" = "$want_row" ] && [ "$got_rc" = "$want_rc" ] && [ "$got_mark" = "$mark" ] || ok=0
    if [ "$ok" = 0 ]; then
        broken=$((broken + 1))
        echo "  step $step, $* answered $answer: wanted rc $want_rc, mark $mark, row '$want_row', message '$want_msg'; got rc $got_rc, mark $got_mark, row '$got_row', message '$got_msg'"
    fi
done
assert_has "S1 every step of the walk follows the law" "broken=0" "broken=$broken"
if [ "$repeats" -ge 10 ] && [ "$retries" -ge 10 ]; then pass "S2 the walk met held-back repeats and retries after an undelivered alert"
else fail "S2 the walk met held-back repeats and retries after an undelivered alert" "repeats=$repeats retries=$retries"; fi

leaked="$(find "$HOME/.himmel" -type f 2>/dev/null)"
if [ -z "$leaked" ]; then pass "S6 no skip-streak state lands under the home directory"; else fail "S6 no skip-streak state lands under the home directory" "$leaked"; fi

[ "$FAILED" -eq 0 ] || { echo "$FAILED FAILURE(S)"; exit 1; }
echo "all passed"
