#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()
# Promise: a hold on a ticket with a live worker parks that worker or is refused, and the tick releases a date hold only once its until has passed.
# Usage: test-ticket-hold.sh
# Platform guard: POSIX bash 3.2+ (shell-only harness).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
HOLD="$REPO_ROOT/scripts/handover/ticket-hold.sh"
AUTO="$HERE/hold-auto-release.sh"
KP=HIMMEL

tmp="$(mktemp -d "${TMPDIR:?}/ticket-hold-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; } # prim-ok: the suite's own private temp root, removed by the EXIT trap below
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); }; }

cat >"$tmp/jira-stub.sh" <<'EOS'
#!/usr/bin/env bash
fx="$FX"
cmd="$1"; key="$2"
echo "$*" >> "$fx/calls.log"
case "$cmd" in
    edit)
        [ ! -e "$fx/edit.fail" ] || exit 1
        case "$3" in
            --add-labels) echo held > "$fx/labels.$key" ;;
            --remove-labels) : > "$fx/labels.$key" ;;
        esac ;;
    get)
        lab=$(cat "$fx/labels.$key" 2>/dev/null)
        printf '{"fields":{"status":{"name":"To Do"},"labels":[%s]}}\n' "${lab:+\"$lab\"}" ;;
    comment) cp "$4" "$fx/comment.last" ;;
    transition) ;;
    *) exit 2 ;;
esac
EOS
cat >"$tmp/park-stub.sh" <<'EOS'
#!/usr/bin/env bash
echo "$1|$2" >> "$FX/park.log"
[ ! -e "$FX/park.fail" ]
EOS
cat >"$tmp/lock-stub.sh" <<'EOS'
#!/usr/bin/env bash
rc=$(cat "$FX/lock.rc" 2>/dev/null || echo 0)
[ "$rc" = 0 ] && { echo free; exit 0; }
[ "$rc" = 2 ] && exit 2
hb=$(date -u -d "@$(( $(date -u +%s) - $(cat "$FX/lock.age" 2>/dev/null || echo 0) ))" +%Y-%m-%dT%H:%M:%SZ)
printf '{\n  "session": "s",\n  "heartbeat": "%s"\n}\nstatus: FRESH\n' "$hb"
exit "$rc"
EOS
cat >"$tmp/census-stub.sh" <<'EOS'
#!/usr/bin/env bash
cat "$FX/census" 2>/dev/null
exit 0
EOS
cat >"$tmp/t3send-stub.sh" <<'EOS'
#!/usr/bin/env bash
echo "$1 $2" >> "$FX/t3.log"
cat > "$FX/t3.stdin"
[ ! -e "$FX/t3.fail" ]
EOS
cat >"$tmp/t3list-stub.sh" <<'EOS'
#!/usr/bin/env bash
[ ! -e "$FX/t3.unreadable" ] || exit 2
printf '{"threads":[%s],"owned":[]}\n' "$(cat "$FX/t3.threads" 2>/dev/null)"
EOS
chmod +x "$tmp/jira-stub.sh" "$tmp/park-stub.sh" "$tmp/lock-stub.sh" "$tmp/census-stub.sh" "$tmp/t3send-stub.sh" "$tmp/t3list-stub.sh"

FX="$tmp/fx"
export FX
export TICKET_STATUS_QUEUE_LOCK="$tmp/lock-stub.sh"
export TICKET_HOLD_PARK_CENSUS="$tmp/census-stub.sh"
export TICKET_HOLD_T3_SEND="$tmp/t3send-stub.sh"
export TICKET_HOLD_T3_LIST="$tmp/t3list-stub.sh"
export WORKER_SESSION_JIRA_CLI="$tmp/jira-stub.sh"
export TICKET_HOLD_PARK_CMD="$tmp/park-stub.sh"
export TICKET_STATUS_STATE_DIR="$tmp/state"
export HOLD_AUTO_RELEASE_HOLD_CMD="bash $HOLD"

reset() {
    rm -rf "$FX" "$tmp/state"
    mkdir -p "$FX" "$tmp/state/workers"
}
worker() {
    printf '{"leg":"%s","state":"%s","doc":""}\n' "$2" "$3" > "$tmp/state/workers/$1.json"
}
mkdoc() {
    printf '# worker\n\n## Results (newest at the bottom)\n- 10:00 %s — x\n' "$2" > "$1"
}
worker_doc() {
    printf '{"leg":"%s","state":"%s","doc":"%s"}\n' "$2" "$3" "$4" > "$tmp/state/workers/$1.json"
}
rows() { jq -r "$1" "$tmp/state/status-events.jsonl" 2>/dev/null; }
hold() { bash "$HOLD" "$@" >"$tmp/out" 2>&1; }

K=$KP-9001

reset
worker $K w-9001 live
hold $K --reason r --owner op; rc=$?
check "park 1: a hold on a ticket with a live worker is refused" "$rc" 3
check "park 1: no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
check "park 1: the worker is not told anything" "$(cat "$FX/park.log" 2>/dev/null)" ""
check "park 1: the refusal is a hold row with result=refused" "$(rows 'select(.event == "hold") | .result + ":" + .stage')" "refused:worker"
check "park 1: the record stays live" "$(jq -r .state "$tmp/state/workers/$K.json")" live

D1="$tmp/$K-N4207-2026-12-21-slug.md"
S1="${D1##*/}"; S1="${S1%.md}"
held_worker() {
    reset
    mkdoc "$D1" "$1"
    worker_doc $K N4207 "${2:-live}" "$D1"
    echo "${3:-11}" > "$FX/lock.rc"
    printf '4242\t%s\t\t\n' "$S1" > "$FX/census"
}

held_worker READY idle
hold $K --reason r --owner op --park-worker; rc=$?
check "park 2: --park-worker holds an idle worker's ticket" "$rc" 0
check "park 2: the worker is told through its full session name, not its short leg id" "$(cut -d'|' -f1 "$FX/park.log")" "$S1"
check "park 2: the notice names the key and the reason" "$(grep -c "HOLD on $K by op: stop work.*Reason: r" "$FX/park.log")" 1
check "park 2: the record is set to parked" "$(jq -r .state "$tmp/state/workers/$K.json")" parked
check "park 2: a worker-park row is logged" "$(rows 'select(.event == "worker-park") | .leg + ":" + .result')" "N4207:parked"
check "park 2: the label is written" "$(cat "$FX/labels.$K")" held

held_worker LIVE live
touch "$FX/park.fail"
hold $K --reason r --owner op --park-worker; rc=$?
check "park 3: a park that fails is exit 1" "$rc" 1
check "park 3: no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
check "park 3: the record stays live" "$(jq -r .state "$tmp/state/workers/$K.json")" live
check "park 3: the failure is a miss row at the park stage" "$(rows 'select(.event == "hold") | .result + ":" + .stage')" "miss:park"

reset
worker $K "" live
hold $K --reason r --owner op --park-worker; rc=$?
check "park 4: a live record with no worker leg cannot be parked" "$rc" 1
check "park 4: and no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""

reset
worker $K w-9001 parked
hold $K --reason r --owner op; rc=$?
check "park 5: an already parked worker needs no flag" "$rc" 0
check "park 5: and is not told again" "$(cat "$FX/park.log" 2>/dev/null)" ""

reset
hold $K --reason r --owner op; rc=$?
check "park 6: a ticket with no worker record holds as before" "$rc" 0
check "park 6: with the label" "$(cat "$FX/labels.$K")" held

reset
worker $K w-9001 live
printf '#\n' > "$tmp/gone.md"
rm -f "$tmp/gone.md"
printf '{"leg":"w-9001","state":"live","doc":"%s"}\n' "$tmp/no-such-doc.md" > "$tmp/state/workers/$K.json"
hold $K --reason r --owner op; rc=$?
check "park 7: a record whose doc is gone is no live worker" "$rc" 0

reset
worker $K w-9001 live
hold $K --release --park-worker; rc=$?
check "park 8: --park-worker with --release is a usage error" "$rc" 2

reset
worker $K w-9001 live
bash "$HOLD" $K --release >"$tmp/out" 2>&1; rc=$?
check "park 9: a release never parks or refuses" "$rc" 0

held_worker LIVE none 12
hold $K --reason r --owner op; rc=$?
check "park 10: a quiet worker still holding its lock (IDLE-HELD) is refused" "$rc" 3
check "park 10: and no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""

held_worker LIVE live 2
hold $K --reason r --owner op; rc=$?
check "park 11: an unreadable lock under a live record is refused, never read as stopped" "$rc" 3

held_worker LIVE live 0
hold $K --reason r --owner op; rc=$?
check "park 12: a live record whose lock is free holds as before" "$rc" 0

held_worker LIVE none 11
hold $K --reason r --owner op; rc=$?
check "park 13: a running session whose record state is none is refused" "$rc" 3

held_worker LIVE none 11
hold $K --reason r --owner op --park-worker; rc=$?
check "park 13: and --park-worker parks it" "$rc" 0
check "park 13: through its full session name" "$(cut -d'|' -f1 "$FX/park.log")" "$S1"

held_worker LIVE none 2
hold $K --reason r --owner op; rc=$?
check "park 17: an unreadable lock under a record whose state is none is refused" "$rc" 3

held_worker LIVE parked 11
hold $K --reason r --owner op; rc=$?
check "park 18: a retry after a failed label edit, with the record already parked, is not refused" "$rc" 0
check "park 18: and the worker is not told twice" "$(cat "$FX/park.log" 2>/dev/null)" ""

held_worker LIVE live 11
: > "$FX/census"
hold $K --reason r --owner op --park-worker; rc=$?
check "park 14: a worker with no resolvable session is a failed park" "$rc" 1
check "park 14: no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
check "park 14: nothing is sent" "$(cat "$FX/park.log" 2>/dev/null)" ""
check "park 14: the record stays live" "$(jq -r .state "$tmp/state/workers/$K.json")" live

t3thread() { printf '%s{"threadId":"%s","state":"%s"}' "$([ -s "$FX/t3.threads" ] && echo ,)" "$1" "$2" >> "$FX/t3.threads"; }

held_worker LIVE live 11
: > "$FX/census"
t3thread th-9001 running
hold $K --reason r --owner op --park-worker --thread th-9001; rc=$?
check "park 15: a T3 worker with no census session is parked through its thread" "$rc" 0
check "park 15: t3-send.sh gets the thread id and - as its two arguments" "$(cat "$FX/t3.log")" "th-9001 -"
check "park 15: the stop notice arrives on its stdin" "$(grep -c "HOLD on $K by op: stop work" "$FX/t3.stdin")" 1
check "park 15: the session sender is not used" "$(cat "$FX/park.log" 2>/dev/null)" ""

reset
worker $K "" none
t3thread th-9001 running
hold $K --reason r --owner op --thread th-9001; rc=$?
check "park 19: --thread naming a running T3 thread is refused when the record has no doc and state none" "$rc" 3
check "park 19: and no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
hold $K --reason r --owner op --thread th-9001 --park-worker; rc=$?
check "park 19: --park-worker parks it through the thread" "$rc" 0
check "park 19: the thread is sent the notice" "$(cat "$FX/t3.log")" "th-9001 -"
check "park 19: and the label is written" "$(cat "$FX/labels.$K")" held

reset
worker $K "" none
t3thread th-9001 waiting
hold $K --reason r --owner op --thread th-9001 --park-worker; rc=$?
check "park 23: --park-worker stops a waiting T3 thread too" "$rc" 0
check "park 23: the thread is sent the notice" "$(cat "$FX/t3.log")" "th-9001 -"
check "park 23: the stop notice arrives on its stdin" "$(grep -c "HOLD on $K by op: stop work" "$FX/t3.stdin")" 1
reset
worker $K "" none
t3thread th-9001 waiting
hold $K --reason r --owner op --thread th-9001; rc=$?
check "park 23: a plain --thread on a waiting thread still holds" "$rc" 0
check "park 23: and nothing is sent" "$(cat "$FX/t3.log" 2>/dev/null)" ""
reset
worker $K "" none
t3thread th-9001 settled
hold $K --reason r --owner op --thread th-9001 --park-worker; rc=$?
check "park 23: --park-worker on a settled thread sends nothing" "$(cat "$FX/t3.log" 2>/dev/null)" ""

reset
worker $K "" none
t3thread th-9001 settled
hold $K --reason r --owner op --thread th-9001; rc=$?
check "park 20: a thread that is not running holds as before" "$rc" 0
check "park 20: and nothing is sent" "$(cat "$FX/t3.log" 2>/dev/null)" ""

reset
worker $K "" none
touch "$FX/t3.unreadable"
hold $K --reason r --owner op --thread th-9001; rc=$?
check "park 21: an unreadable thread list is refused, never read as stopped" "$rc" 3

reset
worker $K "" none
t3thread th-9001 running
touch "$FX/t3.fail"
hold $K --reason r --owner op --thread th-9001 --park-worker; rc=$?
check "park 22: a T3 send that fails is exit 1" "$rc" 1
check "park 22: and no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""

reset
printf '{"leg":"N9","state":"live","doc":"","t3_thread":"th-9001"}\n' > "$tmp/state/workers/$K.json"
t3thread th-9001 running
hold $K --reason r --owner op --park-worker; rc=$?
check "park 24: a recorded t3_thread is found with no --thread" "$rc" 0
check "park 24: the recorded thread is sent the notice" "$(cat "$FX/t3.log")" "th-9001 -"
check "park 24: and the label is written" "$(cat "$FX/labels.$K")" held

reset
worker $K "" none
t3thread th-9001 running
hold $K --reason r --owner op --park-worker --thread th-90O1; rc=$?
check "park 25: --park-worker with a mistyped --thread is exit 1" "$rc" 1
check "park 25: no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
check "park 25: nothing is sent" "$(cat "$FX/t3.log" 2>/dev/null)" ""
check "park 25: the refusal is a miss row at the thread stage" "$(rows 'select(.event == "hold") | .result + ":" + .stage')" "miss:thread"
check "park 25: the message names the thread" "$(grep -c 'th-90O1' "$tmp/out")" 1

reset
worker $K "" none
hold $K --reason r --owner op --park-worker --thread th-9001; rc=$?
check "park 26: an empty thread list is no proof the thread is settled" "$rc" 1
check "park 26: and no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""

reset
worker $K "" none
t3thread th-9001 settled
hold $K --reason r --owner op --park-worker --thread th-9001; rc=$?
check "park 27: a thread the list marks settled still places the hold" "$rc" 0
check "park 27: with the label" "$(cat "$FX/labels.$K")" held
check "park 27: and nothing is sent" "$(cat "$FX/t3.log" 2>/dev/null)" ""

reset
worker $K "" none
t3thread th-9001 running
hold $K --reason r --owner op --thread th-90O1; rc=$?
check "park 28: without --park-worker an absent --thread holds as before" "$rc" 0

reset
printf 'not json\n' > "$tmp/state/workers/$K.json"
t3thread th-9001 running
hold $K --reason r --owner op --park-worker --thread th-9001; rc=$?
check "park 29: a running --thread with an unreadable worker record is exit 1" "$rc" 1
check "park 29: no label is written" "$(cat "$FX/labels.$K" 2>/dev/null)" ""
check "park 29: nothing is sent" "$(cat "$FX/t3.log" 2>/dev/null)" ""

if command -v flock >/dev/null 2>&1 && [ "$(uname -s)" = Linux ]; then
    REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
    held_worker LIVE live 11
    ho="$tmp/ho"; mkdir -p "$ho" "$tmp/xdg" "$tmp/rundir" "$tmp/t"
    chmod 700 "$tmp/xdg"
    (
        unset TICKET_HOLD_PARK_CMD
        export HANDOVER_DIR="$ho" XDG_RUNTIME_DIR="$tmp/xdg" HIMMEL_CONSOLE_RUNDIR="$tmp/rundir" TMPDIR="$tmp/t"
        bash "$HOLD" $K --reason r --owner op --park-worker >"$tmp/out" 2>&1
    ); rc=$?
    check "park 16: the default send delivers through inbox-send.sh" "$rc" 0
    check "park 16: the inbox is named for the full session" "$(ls "$ho/inbox")" "$S1.md"
    hook_out() {
        printf 'claude\0-n\0%s\0' "$1" > "$tmp/cmdline"
        CLAUDE_PROJECT_DIR="$REPO_ROOT" CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$tmp/cmdline" HANDOVER_DIR="$ho" \
            HIMMEL_CONSOLE_RUNDIR="$tmp/rundir" XDG_RUNTIME_DIR="$tmp/xdg" TMPDIR="$tmp/t" \
            bash "$REPO_ROOT/scripts/hooks/claudex-inbox-hook.sh" </dev/null 2>/dev/null
    }
    check "park 16: the worker named by the short leg id receives nothing" "$(hook_out N4207)" ""
    check "park 16: the worker named by its full session receives the stop notice through the real hook" "$(hook_out "$S1" | grep -c "HOLD on $K by op: stop work")" 1
fi

reset
hold $K --reason r --owner op --kind date --until 2026-12-30
check "hold comment 1: a date hold's comment says it is released automatically" "$(grep -c 'until: 2026-12-30 (released automatically' "$FX/comment.last")" 1
reset
hold $K --reason r --owner op --kind operator --until 2026-12-30
check "hold comment 2: another kind's until stays advisory" "$(grep -c 'until: 2026-12-30 (advisory)' "$FX/comment.last")" 1

hold_row() { printf '{"ts":"2026-12-01T00:00:00Z","event":"hold","key":"%s","owner":"op","reason":"r","kind":"%s","until":"%s","result":"moved"}\n' "$1" "$2" "$3" >> "$tmp/state/status-events.jsonl"; }
labelled() { echo held > "$FX/labels.$1"; }
export HOLD_AUTO_RELEASE_TODAY=2026-12-21
A=$KP-9101 B=$KP-9102 C=$KP-9103 D=$KP-9104

reset
hold_row $A date 2026-12-22
labelled $A
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 1: a date hold with an until in the future stays held" "$rc/$out" "0/"
check "auto 1: the label stands" "$(cat "$FX/labels.$A")" held
check "auto 1: and no Jira call is made" "$(cat "$FX/calls.log" 2>/dev/null)" ""

reset
hold_row $A date 2026-12-21
labelled $A
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 2: the until date itself still holds" "$rc/$out" "0/"

reset
hold_row $A date 2026-12-20
labelled $A
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 3: an expired date hold is released" "$rc/$out" "0/hold-auto-release=1/1 released=$A"
check "auto 3: the label is removed" "$(cat "$FX/labels.$A")" ""
check "auto 3: a hold-release row is logged for the state DB" "$(rows 'select(.event == "hold-release" and .result == "moved") | .key + ":" + .owner')" "$A:hold-expiry"
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 4: a second run releases nothing" "$rc/$out" "0/"
check "auto 4: and makes no second label edit" "$(grep -c '^edit' "$FX/calls.log")" 1
check "auto 4: and logs no second release row" "$(rows 'select(.event == "hold-release") | .key' | grep -c .)" 1

reset
hold_row $A gate 2026-12-01
hold_row $B operator ""
hold_row $C date 2026-12-01
labelled $A; labelled $B; labelled $C
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 5: only the expired date hold is released" "$rc/$out" "0/hold-auto-release=1/1 released=$C"
check "auto 5: a gate hold with a past until stays" "$(cat "$FX/labels.$A")" held
check "auto 5: an operator hold with no until stays" "$(cat "$FX/labels.$B")" held

reset
hold_row $A date 2026-12-01
printf '{"ts":"2026-12-02T00:00:00Z","event":"hold-release","key":"%s","result":"moved"}\n' $A >> "$tmp/state/status-events.jsonl"
hold_row $A date 2026-12-30
labelled $A
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 6: a re-hold with a later until replaces the expired one" "$rc/$out" "0/"

reset
hold_row $A date 2026-12-01
printf '{"ts":"2026-12-02T00:00:00Z","event":"hold-release","key":"%s","result":"moved"}\n' $A >> "$tmp/state/status-events.jsonl"
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 7: a hold released by hand is not released again" "$rc/$out" "0/"

reset
hold_row $A date 2026-12-01
hold_row $D date 2026-12-02
labelled $A; labelled $D
touch "$FX/edit.fail"
out=$(bash "$AUTO" 2>"$tmp/err"); rc=$?
check "auto 8: a failed release exits 1 and names the keys" "$rc/$out" "1/hold-auto-release=0/2 failed=$A,$D"
check "auto 8: the warning is on stderr" "$(grep -c "WARN $A: the release failed" "$tmp/err")" 1
check "auto 8: the label stands" "$(cat "$FX/labels.$A")" held
rm -f "$FX/edit.fail"
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 8: the next run retries and releases both" "$rc/$out" "0/hold-auto-release=2/2 released=$A,$D"

reset
printf 'not json\n' > "$tmp/state/status-events.jsonl"
hold_row $A date 2026-12-01
labelled $A
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 9: a garbled log row is skipped" "$rc/$out" "0/hold-auto-release=1/1 released=$A"

reset
out=$(bash "$AUTO" 2>&1); rc=$?
check "auto 10: no log is nothing to do" "$rc/$out" "0/"

out=$(HOLD_AUTO_RELEASE_TODAY=nope bash "$AUTO" 2>&1); rc=$?
check "auto 11: a bad today is a usage error" "$rc" 2

reset
bash "$HERE/ticket-hold.sh" "$K" --reason r --owner op >"$tmp/out" 2>&1; rc=$?
check "fwd 1: old chief-kit/ticket-hold.sh holds through the forwarder" "$rc:$(cat "$FX/labels.$K" 2>/dev/null)" "0:held"
mkdir -p "$tmp/fwd/chief-kit"
cp "$HERE/ticket-hold.sh" "$tmp/fwd/chief-kit/ticket-hold.sh"
printf '%s\n' 'printf "forwarded:%s" "$#"; printf "|%s" "$@"; exit 7' > "$tmp/fwd/ticket-hold.sh"
fwd_out="$(bash "$tmp/fwd/chief-kit/ticket-hold.sh" a 'b c' 2>&1)"; fwd_rc=$?
check "fwd 2: chief-kit/ticket-hold.sh forwards arguments and exit to ../ticket-hold.sh" "$fwd_rc:$fwd_out" "7:forwarded:2|a|b c"

echo "ticket-hold: $fails failed"
[ "$fails" -eq 0 ]
