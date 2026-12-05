#!/usr/bin/env bash
# test-checks-batch3.sh — the batch 3 check scripts under scripts/proof/checks/himmel: the file
# contract of each, and fixture runs of each per outcome (pass, fail, not yet) on a fixed clock.
# Exit: 0 = all pass, 1 = a case failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/checks/himmel"
FAILED=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (want '$2', got '$3')"; FAILED=$((FAILED + 1)); fi
}

# shellcheck source=../lib/git-clean.sh
. "$REAL/scripts/lib/git-clean.sh"
git_env_scrub
# shellcheck source=../lib/timeout-bin.sh
. "$REAL/scripts/lib/timeout-bin.sh"
[ -n "$_TIMEOUT_BIN" ] || { echo "SKIP no GNU timeout: the runner runs no check without one"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP no jq"; exit 0; }

W="$(mktemp -d -t proof-batch3.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
unset HANDOVER_DIR USER_SLUG HIMMEL_BUCKET_DIR HIMMEL_PROOF_STATE_DIR

NUMBERS="11217 11218 11219 11216 8973 12011 11705 11215 11962"
for n in $NUMBERS; do
    f="$SRC/$n.sh"
    name="himmel/$n.sh"
    [ -f "$f" ] || { check "$name exists" yes no; continue; }
    check "$name opens with the env bash line" '#!/usr/bin/env bash' "$(sed -n 1p "$f")"
    check "$name has one expires day" 1 "$(grep -c -E '^# expires: [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$f")"
    check "$name needs the station" 1 "$(grep -c -E '^# needs: station$' "$f")"
    check "$name parses" 0 "$(bash -n "$f" >/dev/null 2>&1; echo $?)"
    check "$name names no ticket key" 0 "$(grep -c -E '[A-Z][A-Z0-9]+-[0-9]+' "$f")"
    check "$name has no tmp literal" 0 "$(grep -c -F -- "$(printf '/%s' tmp)" "$f")"
    check "$name starts no Claude session" 0 "$(grep -c -E '(^|[^a-z])claude( |$)' "$f")"
    check "$name reads no env beyond the runner's" 0 "$(grep -c -E '\$\{?(GH_|JIRA_|HIMMEL_|CLAUDE_)' "$f")"
done

DATE_BIN="$(command -v date)"
JQDIR="$(dirname "$(command -v jq)")"
FAKE="$W/fakebin"
mkdir -p "$FAKE"
PATHX="$FAKE:$JQDIR:/usr/bin:/bin"
DAY=86400
set_now() {
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$1" = "-u" ] && [ "$2" = "+%%s" ]; then echo %s; else exec "%s" "$@"; fi\n' "$1" "$DATE_BIN" > "$FAKE/date"
    chmod +x "$FAKE/date"
}
TNOW=1796900000
END=$((TNOW / DAY * DAY))
set_now "$TNOW"

iso() { jq -nr --argjson e "$1" '$e | todate'; }
const_of() { sed -n "s/^$2=\([0-9]*\)\$/\1/p" "$SRC/$1.sh" | head -n 1; }

run_check() {
    local f="$1" cwd="$2" home="$3" path="$4" tmp
    tmp="$(mktemp -d "$W/run.XXXXXX")" || return 99
    (cd "$cwd" && env -i PATH="$path" HOME="$home" LANG=C TMPDIR="$tmp" PROOF_BUCKET="$W/bucket" \
        "$_TIMEOUT_BIN" -k 5 60 bash "$f" < /dev/null > "$W/out" 2>&1)
}
rc_of() { run_check "$@"; echo "$?"; }
out_has() { grep -c -F -- "$1" "$W/out"; }

lrow() {
    jq -nc --arg c "$1" --argjson n "$2" --argjson t "$3" --argjson r "$4" --arg ts "$(iso "$5")" \
        '{ts: $ts, class: $c, count: $n, last_ts: ($t * 1000), recovered: $r}'
}
fresh() { lrow "other/Tool" 1 $((END - 3600)) null $((END - 3600)); }

FH="$W/h"
mkdir -p "$FH/.himmel"
LEDGER="$FH/.himmel/leg-failures.jsonl"

F="$SRC/11217.sh"
MERGE="$(const_of 11217 merge)"
MDAY=$((MERGE / DAY * DAY))
POST=$((END - 3 * DAY))
PRE=$((MDAY - 2 * DAY))
CLS="error/Bash:cr-gate-exit-14"
rm -f "$LEDGER"
check "cr-gate: no ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 10 "$POST" null "$POST"; lrow "$CLS" 40 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
check "cr-gate: 10 after against 40 before passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
check "cr-gate: the evidence names both counts" 1 "$(out_has ': 10 in the 7 days from')"
{ lrow "$CLS" 20 "$POST" null "$POST"; lrow "$CLS" 40 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
check "cr-gate: exactly half passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 30 "$POST" null "$POST"; lrow "$CLS" 40 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
check "cr-gate: more than half before is not yet (a filed cause may stand in)" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 0 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "cr-gate: no count before the merge is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 10 "$POST" null "$POST"; lrow "$CLS" 40 "$PRE" null "$PRE"; } > "$LEDGER"
check "cr-gate: a ledger whose newest row is before the last window day is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 10 "$POST" null "$POST"; lrow "$CLS" 40 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
set_now $((MDAY + 3 * DAY + 100))
check "cr-gate: a window that starts before the merge day ends is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/11218.sh"
MDAY=$(($(const_of 11218 merge) / DAY * DAY))
{ lrow "error/Grep" 5 "$POST" null "$POST"; lrow "error/Glob" 5 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "grep+glob: 10 in the window passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "error/Grep" 15 "$POST" null "$POST"; lrow "error/Glob" 5 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "grep+glob: exactly 20 passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "error/Grep" 15 "$POST" null "$POST"; lrow "error/Glob" 6 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "grep+glob: 21 fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "error/Grep" 50 $((MDAY - DAY)) null $((MDAY - DAY)); fresh; } > "$LEDGER"
check "grep+glob: a count from before the window is not counted" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "error/Grep" 1 "$POST" null "$POST"; } > "$LEDGER"
check "grep+glob: a stale ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
rm -f "$LEDGER"
check "grep+glob: no ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
fresh > "$LEDGER"
set_now $((MDAY + 3 * DAY + 100))
check "grep+glob: a window that starts before the merge day ends is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/11219.sh"
CLS="denied/block-subagent-release-operator"
{ lrow "$CLS" 10 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "operator fence: exactly 10 passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 6 "$POST" null "$POST"; lrow "$CLS" 5 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "operator fence: 11 over two rows fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 11 "$POST" null "$POST"; } > "$LEDGER"
check "operator fence: a stale ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
rm -f "$LEDGER"
check "operator fence: no ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
fresh > "$LEDGER"
set_now $(($(const_of 11219 merge) / DAY * DAY + 3 * DAY + 100))
check "operator fence: a window that starts before the merge day ends is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/8973.sh"
MDAY=$(($(const_of 8973 merge) / DAY * DAY))
PRE=$((MDAY - 2 * DAY))
CLS="error/Bash:no-such-file"
{ lrow "$CLS" 70 "$POST" null "$POST"; lrow "$CLS" 100 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
check "no-such-file: 70 against 100 passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 71 "$POST" null "$POST"; lrow "$CLS" 100 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
check "no-such-file: 71 against 100 fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 5 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "no-such-file: no count before the merge is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 5 "$POST" null "$POST"; lrow "$CLS" 100 "$PRE" null "$PRE"; } > "$LEDGER"
check "no-such-file: a stale ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
rm -f "$LEDGER"
check "no-such-file: no ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 5 "$POST" null "$POST"; lrow "$CLS" 100 "$PRE" null "$PRE"; fresh; } > "$LEDGER"
set_now $((MDAY + 3 * DAY + 100))
check "no-such-file: a window that starts before the merge day ends is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/11216.sh"
MDAY=$(($(const_of 11216 merge) / DAY * DAY))
CLS="denied/guard-worker-context-handoff"
{ lrow "$CLS" 6 "$POST" true "$POST"; lrow "$CLS" 4 "$POST" false "$POST"; fresh; } > "$LEDGER"
check "handoff: 6 of 10 recovered passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 5 "$POST" true "$POST"; lrow "$CLS" 5 "$POST" false "$POST"; fresh; } > "$LEDGER"
check "handoff: exactly half recovered is not yet (a filed cause may stand in)" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 5 "$POST" null "$POST"; fresh; } > "$LEDGER"
check "handoff: denials with no recorded outcome are not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 6 "$POST" true "$POST"; lrow "$CLS" 4 "$POST" false "$POST"; } > "$LEDGER"
check "handoff: a stale ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
rm -f "$LEDGER"
check "handoff: no ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ lrow "$CLS" 6 "$POST" true "$POST"; fresh; } > "$LEDGER"
set_now $((MDAY + 3 * DAY + 100))
check "handoff: a window that starts before the merge day ends is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/12011.sh"
MERGE="$(const_of 12011 merge)"
OUTBOX="$FH/.claude/handover/bridge/monitor/outbox.jsonl"
mkdir -p "$(dirname "$OUTBOX")"
YDAY=$((END - DAY))
orow() {
    jq -nc --arg t "$1" --arg k "$2" --arg at "$(iso "$3" | sed 's/Z$/.123Z/')" '{text: $t, kind: $k, at: $at}'
}
put_outbox() {
    local i=0
    {
        while [ "$i" -lt "$1" ]; do
            orow "grant abc$i for \`npx\` [Code from External] from session s (chief c) approved" afk-grant-approved $((YDAY + 3600))
            i=$((i + 1))
        done
        orow "himmel-doctor: 1 new finding" cadence:himmel-doctor $((YDAY + 7200))
        orow "grant zzz for \`npx\` [Code from External] from session s approved" afk-grant-approved $((YDAY - DAY + 3600))
        orow "grant yyy for \`git\` [Code from External] from session s approved" afk-grant-approved $((YDAY + 3600))
    } > "$OUTBOX"
}
rm -f "$OUTBOX"
check "npx grants: no outbox is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_outbox 0
check "npx grants: none that day passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
check "npx grants: the evidence names the count and the baseline" 1 "$(out_has ': 0, against 21 in the 24 h before')"
put_outbox 20
check "npx grants: 20 passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
check "npx grants: other days and other programs are not counted" 1 "$(out_has ': 20, against 21')"
put_outbox 21
check "npx grants: 21 fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
orow "himmel-doctor: 1 new finding" cadence:himmel-doctor $((YDAY - DAY)) > "$OUTBOX"
check "npx grants: an outbox with no row that day is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_outbox 0
set_now $((MERGE / DAY * DAY + DAY + DAY / 2))
check "npx grants: a day that is not a full day after the merge is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

F="$SRC/11705.sh"
MERGE="$(const_of 11705 merge)"
WSTART=$((MERGE / DAY * DAY + DAY))
RL="$FH/.himmel/state/usage/route-ledger.jsonl"
mkdir -p "$(dirname "$RL")"
rrow() {
    jq -nc --arg ev "$1" --arg cl "$2" --arg id "$3" --arg tm "$(iso "$4")" '{event: $ev, class: $cl, route_id: $id, time: $tm}'
}
rm -f "$RL"
check "haiku miss: no route ledger is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ rrow ask leaf r1 $((WSTART + 3600)); rrow ask leaf r2 $((WSTART + 7200)); rrow ask leaf r3 $((WSTART + DAY)); rrow ask leaf r4 $((WSTART + 2 * DAY)); rrow step standard r2 $((WSTART + 7300)); rrow ask standard r9 $((WSTART + 6 * DAY + 100)); rrow ask leaf "" $((WSTART + 3 * DAY)); } > "$RL"
check "haiku miss: leaf asks in the window read a rate" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
check "haiku miss: 1 of 4 leaf asks stepped" 1 "$(out_has '1 of 4 leaf asks stepped to a larger model (25 percent)')"
{ rrow ask leaf r1 $((WSTART - 3600)); rrow ask leaf r2 $((WSTART + 7 * DAY + 3600)); rrow ask standard r9 $((WSTART + 6 * DAY + 100)); } > "$RL"
check "haiku miss: leaf asks outside the 7 days are not counted, so no rate is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
{ rrow ask leaf r1 $((WSTART + 3600)); } > "$RL"
check "haiku miss: no ask row on the last window day is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now $((WSTART + 6 * DAY + 100))
check "haiku miss: the 7 days not over is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
set_now "$TNOW"

for n in 11217 11218 11219 8973 11216; do
    lrow "other/Tool" 1 $((END - 10 * DAY)) null $((END - 3600)) > "$LEDGER"
    check "$n: a fresh ledger with no row inside the window is not yet" 2 "$(rc_of "$SRC/$n.sh" "$REAL" "$FH" "$PATHX")"
done

F="$SRC/11215.sh"
MERGE="$(const_of 11215 merge)"
PANEL="$FH/.himmel/eval/review-panel"
rm -rf "$PANEL"
check "sweep manifest: no panel folder is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_manifest() {
    mkdir -p "$PANEL/$1"
    printf '%s\n' "$2" > "$PANEL/$1/run-manifest.json"
}
mkdir -p "$PANEL"
check "sweep manifest: an empty panel folder is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
AFTER="$(iso $((MERGE + 3 * DAY)))"
AFTER_END="$(iso $((MERGE + 3 * DAY + 2400)))"
BEFORE="$(iso $((MERGE - 3 * DAY)))"
BEFORE_END="$(iso $((MERGE - 3 * DAY + 2400)))"
put_manifest "d-paired-1/head-1" "{\"started_at\":\"$BEFORE\",\"finished_at\":\"$BEFORE_END\",\"protocol\":{\"env\":{\"CRITIC_PARALLEL\":\"1\"}}}"
check "sweep manifest: only a sweep from before the merge is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_manifest "d-paired-2/head-1" "{\"started_at\":\"$AFTER\",\"protocol\":{\"env\":{\"CRITIC_PARALLEL\":\"1\"}}}"
check "sweep manifest: a sweep with no finish time is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_manifest "d-solo/head-1" "{\"started_at\":\"$AFTER\",\"finished_at\":\"$AFTER_END\",\"protocol\":{\"env\":{\"CRITIC_PARALLEL\":\"1\"}}}"
check "sweep manifest: a run that is not a paired sweep is not counted" 2 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_manifest "d-paired-3/head-1" "{\"started_at\":\"$AFTER\",\"finished_at\":\"$AFTER_END\",\"protocol\":{\"env\":{\"OTHER\":\"1\"}}}"
check "sweep manifest: a finished paired sweep without the parallel setting fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
put_manifest "d-paired-4/base-1" "{\"started_at\":\"$AFTER\",\"finished_at\":\"$AFTER_END\",\"protocol\":{\"env\":{\"CRITIC_PARALLEL\":\"1\"}}}"
check "sweep manifest: a finished paired sweep with the parallel setting passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$PATHX")"
check "sweep manifest: the evidence names the setting and the wall time" 1 "$(out_has 'CRITIC_PARALLEL=1, wall time 2400s')"

F="$SRC/11962.sh"
P="$W/primary"
mkdir -p "$P/scripts"
printf '#!/usr/bin/env bash\ncat "%s"\n' "$W/doctor.out" > "$P/scripts/himmel-doctor.sh"
git init -q "$P"
printf 'x\n' > "$P/tracked.txt"
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
put_doctor() { printf 'himmel-doctor\nINFO C76-duplicate-plugin-installs: live entries\n%s\nSummary: x\n' "$1" > "$W/doctor.out"; }
put_doctor "OK C76-duplicate-plugin-installs: no plugin has 2 or more project/local entries for a folder that is gone"
check "doctor C76: OK and a clean checkout passes" 0 "$(rc_of "$F" "$P" "$FH" "$PATHX")"
check "doctor C76: the evidence quotes the verdict" 1 "$(out_has 'C76 reads OK and the primary checkout')"
printf 'y\n' > "$P/untracked.txt"
check "doctor C76: OK and a dirty checkout fails" 1 "$(rc_of "$F" "$P" "$FH" "$PATHX")"
rm -f "$P/untracked.txt"
put_doctor "FAIL C76-duplicate-plugin-installs: plugin(s) with project/local installs for folders that no longer exist"
check "doctor C76: a FAIL verdict is not yet" 2 "$(rc_of "$F" "$P" "$FH" "$PATHX")"
put_doctor "WARN C76-duplicate-plugin-installs: something"
check "doctor C76: a WARN verdict is not yet" 2 "$(rc_of "$F" "$P" "$FH" "$PATHX")"
printf 'himmel-doctor\nINFO C76-duplicate-plugin-installs: claude not resolvable -- skipped\n' > "$W/doctor.out"
check "doctor C76: no verdict line is not yet" 2 "$(rc_of "$F" "$P" "$FH" "$PATHX")"
check "doctor C76: no doctor script is not yet" 2 "$(rc_of "$F" "$W" "$FH" "$PATHX")"

[ "$FAILED" -eq 0 ] || { echo "$FAILED case(s) failed"; exit 1; }
echo "all cases passed"
