#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()
# Promise: a hold on a ticket with a live worker parks that worker or is refused, and the tick releases a date hold only once its until has passed.
# Usage: test-ticket-hold.sh
# Platform guard: POSIX bash 3.2+ (shell-only harness).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOLD="$HERE/ticket-hold.sh"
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
    transition | comment) ;;
    *) exit 2 ;;
esac
EOS
cat >"$tmp/park-stub.sh" <<'EOS'
#!/usr/bin/env bash
echo "$1|$2" >> "$FX/park.log"
[ ! -e "$FX/park.fail" ]
EOS
chmod +x "$tmp/jira-stub.sh" "$tmp/park-stub.sh"

FX="$tmp/fx"
export FX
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

reset
worker $K w-9001 idle
hold $K --reason r --owner op --park-worker; rc=$?
check "park 2: --park-worker holds an idle worker's ticket" "$rc" 0
check "park 2: the worker leg is told to stop" "$(cut -d'|' -f1 "$FX/park.log")" w-9001
check "park 2: the notice names the key and the reason" "$(grep -c "HOLD on $K by op: stop work.*Reason: r" "$FX/park.log")" 1
check "park 2: the record is set to parked" "$(jq -r .state "$tmp/state/workers/$K.json")" parked
check "park 2: a worker-park row is logged" "$(rows 'select(.event == "worker-park") | .leg + ":" + .result')" "w-9001:parked"
check "park 2: the label is written" "$(cat "$FX/labels.$K")" held

reset
worker $K w-9001 live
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

echo "ticket-hold: $fails failed"
[ "$fails" -eq 0 ]
