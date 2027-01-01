#!/usr/bin/env bash
# Promise: on, off and status of the search refresh after a merge, and the runner `on` writes, do what the search refresh needs.
# Hermetic: a fake crontab, a throwaway HOME, a stub in place of the refresh. Bash 3.2 compatible.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
CAD="$DIR/post-merge-cadence.sh"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (want '$2', got '$3')"; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$2' in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail "$1 ('$2' in: $3)" ;; *) pass "$1" ;; esac; }
reg() { jq -e "$2" "$HIMMEL_OBSERVABILITY_CONFIG" >/dev/null 2>&1 && pass "$1" || fail "$1 ($(cat "$HIMMEL_OBSERVABILITY_CONFIG" 2>/dev/null))"; }

W="$(mktemp -d -t post-merge-cad.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" USERPROFILE="$W/home"
export HIMMEL_OBSERVABILITY_CONFIG="$W/observability.json" HIMMEL_CRONTAB_LOCK="$W/crontab.lock"
export QMD_CADENCE_CRONTAB="$W/bin/crontab" QMD_CADENCE_BAT_DIR="$W/runners dir"
mkdir -p "$HOME/.himmel" "$W/bin"
TAB="$W/tab"; export TAB
RUNNER="$QMD_CADENCE_BAT_DIR/post-merge-refresh.sh"
LOG="$QMD_CADENCE_BAT_DIR/post-merge/post-merge-refresh.log"
cat > "$W/bin/crontab" <<'SH'
#!/bin/sh
case "$1" in
    -l) [ ! -e "$TAB.unreadable" ] || { echo "crontab: permission denied" >&2; exit 1; }
        [ -f "$TAB" ] || { echo "no crontab for tester" >&2; exit 1; }
        cat "$TAB" ;;
    -) [ ! -e "$TAB.unwritable" ] || exit 1; cat > "$TAB" ;;
    *) exit 2 ;;
esac
SH
for t in bun qmd; do printf '#!/bin/sh\nexit 0\n' > "$W/bin/$t"; done
chmod +x "$W/bin/crontab" "$W/bin/bun" "$W/bin/qmd"
PATH="$W/bin:$PATH"

run() { OUT="$(bash "$CAD" "$@" 2>&1)"; RC=$?; }
own() { grep '# HIMMEL-PostMergeRefresh$' "$TAB"; }
others() { printf '# my table\n5 4 * * * /usr/bin/true # mine\n\n15 * * * * /x/qmd.sh # HIMMEL-Qmd-Reindex\n'; }

echo "== on"
others > "$TAB"; cp "$TAB" "$W/before"
run on
eq "on exits 0" 0 "$RC"
eq "on adds one row" 1 "$(own | wc -l | tr -d ' ')"
has "the row fires every minute" "* * * * * " "$(own)"
eq "every other row is byte-identical" "$(cat "$W/before")" "$(grep -v '# HIMMEL-PostMergeRefresh$' "$TAB")"
[ -x "$RUNNER" ] && pass "the runner is there and executable" || fail "the runner is there and executable"
has "the runner runs the search step" "post-merge-refresh.sh --halves search" "$(cat "$RUNNER")"
hasnt "the runner writes no flow row of its own" "flow-run-ledger" "$(cat "$RUNNER")"
hasnt "the runner never clears an alert" " clear " "$(cat "$RUNNER")"
reg "the task is registered" 'any(.expected_tasks[]; . == "HIMMEL-PostMergeRefresh")'
reg "the flow is registered with its cadence and stall deadline" 'any(.flows[]; .name == "post-merge-keyword" and .cadence_seconds == 604800 and .stall_deadline_seconds == 3600)'
eval "set -- $(own | cut -d' ' -f6- | sed 's/ # HIMMEL.*//')"
eq "the row's command is the runner's path, spaces included" "$RUNNER" "$1"

echo "== status"
run status
has "status says armed, with the schedule" "ARMED      HIMMEL-PostMergeRefresh (cron: * * * * *)" "$OUT"
cp "$TAB" "$W/armed"
run on
eq "a second on leaves the table as it is" "$(cat "$W/armed")" "$(cat "$TAB")"
sed 's/^\* \* \* \* \* \(.*PostMergeRefresh\)$/*\/7 * * * * \1/' "$W/armed" > "$TAB"
row="$(own)"; printf '%s\n' "$row" >> "$TAB"
run on
eq "on keeps a schedule the user set and drops a duplicate row" "*/7 * * * *" "$(own | cut -d' ' -f1-5)"
{ others; printf '#* * * * * /old/post-merge-refresh.sh # HIMMEL-PostMergeRefresh\n'; } > "$TAB"
cp "$TAB" "$W/before"
run status
has "a commented-out row reads as paused" "paused     HIMMEL-PostMergeRefresh" "$OUT"
run off
eq "off leaves a commented-out row alone" "$(cat "$W/before")" "$(cat "$TAB")"
run status
has "the commented-out row is still there after off" "paused" "$OUT"

echo "== the runner under cron's bare environment"
others > "$TAB"; run on
fire() {
    local content
    printf '#!/bin/sh\n%s\n' "$1" > "$W/stub.sh"
    content="$(cat "$RUNNER")"
    content="${content//"$(printf '%q' "$DIR/post-merge-refresh.sh")"/$W/stub.sh}"
    case "$content" in *"$W/stub.sh"*) ;; *) fail "fixture: the refresh's path is not in the runner"; return ;; esac
    printf '%s\n' "$content" > "$W/under-test.sh"
    (cd "$W" && env -i HOME="$HOME" PATH=/usr/bin:/bin STUB_OUT="$W/stub.out" CADENCE_ALERT_SEND_CMD=/bin/true \
        CADENCE_ALERT_FILE="$W/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent" \
        CADENCE_ALERT_SEND_FAILED_MARK="$W/send-failed" HIMMEL_FLOW_RUNS_LEDGER="$W/flows.jsonl" /bin/sh "$W/under-test.sh") >/dev/null 2>&1
}
fire 'exit 7'
has "a refresh that dies raises post-merge-tick" "post-merge-tick" "$(cat "$W/alerts.log" 2>/dev/null)"
has "the log records the exit" "[exit rc=7]" "$(cat "$LOG")"
rm -f "$W/alerts.log"
fire 'exit 0'
[ ! -s "$W/alerts.log" ] && pass "a clean refresh raises nothing" || fail "a clean refresh raises nothing"
[ ! -e "$W/flows.jsonl" ] && pass "the runner writes no flow row" || fail "the runner writes no flow row"
# shellcheck disable=SC2016  # $t and $STUB_OUT expand in the stub
fire 'for t in bun qmd; do command -v "$t" || echo "no-$t"; done > "$STUB_OUT"; pwd -P >> "$STUB_OUT"'
eq "bun and qmd resolve, and it runs from the runner's folder" "$W/bin/bun $W/bin/qmd $(cd "$QMD_CADENCE_BAT_DIR" && pwd -P)" "$(tr '\n' ' ' < "$W/stub.out" | sed 's/ $//')"
printf 'small\n' > "$LOG"
fire 'exit 0'
[ ! -e "$LOG.prev" ] && pass "a small log is not rotated" || fail "a small log is not rotated"
has "a small log keeps its earlier line" "small" "$(cat "$LOG")"
head -c 1500000 /dev/zero | tr '\0' x > "$LOG"
fire 'exit 0'
[ "$(wc -c < "$LOG" | tr -d ' ')" -lt 1048576 ] && pass "a log over 1 MB starts again" || fail "a log over 1 MB starts again"
eq "the old log is kept as .prev" 1500000 "$(wc -c < "$LOG.prev" 2>/dev/null | tr -d ' ')"

echo "== off"
run off
eq "off exits 0" 0 "$RC"
eq "off leaves every other row byte-identical" "$(others)" "$(cat "$TAB")"
[ ! -e "$RUNNER" ] && pass "off removes the runner" || fail "off removes the runner"
reg "off removes the task and the flow" 'all(.expected_tasks[]; . != "HIMMEL-PostMergeRefresh") and all(.flows[]; .name != "post-merge-keyword")'
run off
eq "a second off exits 0" 0 "$RC"
run status
has "status says not armed" "not armed  HIMMEL-PostMergeRefresh" "$OUT"

echo "== a crontab that cannot be read or written"
: > "$TAB.unreadable"
for v in on off status; do run "$v"; eq "$v exits 4 on an unreadable crontab" 4 "$RC"; done
[ ! -e "$RUNNER" ] && pass "and on writes no runner" || fail "and on writes no runner"
eq "and the table is as it was" "$(others)" "$(cat "$TAB")"
rm -f "$TAB.unreadable"; : > "$TAB.unwritable"
run on
eq "on exits 4 on a crontab it cannot write" 4 "$RC"
[ -z "$(ls "$QMD_CADENCE_BAT_DIR"/post-merge-refresh.sh* 2>/dev/null)" ] && pass "and leaves no runner behind" || fail "and leaves no runner behind"
rm -f "$TAB.unwritable"

echo "== usage"
for v in "" bogus "on now"; do
    # shellcheck disable=SC2086  # word splitting gives the argument list
    run $v
    eq "'$v' exits 1" 1 "$RC"
done

echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
