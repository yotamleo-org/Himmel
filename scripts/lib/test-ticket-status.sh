#!/usr/bin/env bash
# A parked marker after WRAPPED must keep the worker parked, in either spelling.
# Platform guard: POSIX bash 3.2+.
# shellcheck disable=SC2034  # TS_OWNER_HELD is read by ts_owner in the sourced lib
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/testlib-stand-in-program.sh"

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/ticket-status.sh
# shellcheck disable=SC1091
. "$HERE/ticket-status.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ticket-status-test.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
base_path=$PATH
fails=0
check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: expected [$3] got [$2]"
        fails=$((fails + 1))
    fi
}

printf '#!/usr/bin/env bash\nexit 11\n' > "$tmp/lock.sh"
chmod +x "$tmp/lock.sh"
export TICKET_STATUS_QUEUE_LOCK="$tmp/lock.sh"
export QUEUE_LOCK_IDLE_WARN_SECONDS=2700
for marker in PARKED-USAGE PARKED-BANK; do
    printf -- '- 10:00 LIVE — started\n- 10:10 WRAPPED — ended\n- 10:20 %s — usage limit\n' "$marker" > "$tmp/worker.md"
    check "$marker is the newest marker after WRAPPED" "$(ts_marker_newest "$tmp/worker.md")" PARKED-USAGE
    check "$marker reports a parked worker, not wrapped" "$(ts_worker_state "$tmp/worker.md")" parked
    _ts_worker_state "$tmp/worker.md"
    check "$marker still reads its held lock" "$TS_LOCK_HELD" yes
done

printf -- '- 10:30 SUCCESSION accepted: next-chief replaces prior-chief\n' >> "$tmp/worker.md"
check "SUCCESSION after parking remains the newest marker" "$(ts_marker_newest "$tmp/worker.md")" SUCCESSION
check "SUCCESSION after parking resumes a live worker" "$(ts_worker_state "$tmp/worker.md")" live

printf -- '- 10:00 WRAPPED\n- PARKED-USAGE — usage limit\n' > "$tmp/worker.md"
check "untimestamped parked bullet overrides WRAPPED" "$(ts_marker_newest "$tmp/worker.md")" PARKED-USAGE
printf -- '- 10:00 WRAPPED\n- 10:20 **PARKED-USAGE** — usage limit\n' > "$tmp/worker.md"
check "bold parked bullet overrides WRAPPED" "$(ts_marker_newest "$tmp/worker.md")" PARKED-USAGE

export TICKET_STATUS_STATE_DIR="$tmp/state" TS_SNAPSHOT_DIR="$tmp/snap" TS_EVENT=sweep
mkdir -p "$TICKET_STATUS_STATE_DIR/workers" "$TS_SNAPSHOT_DIR"
printf 'ACME-9001\tTask\tIn Progress\n' > "$TS_SNAPSHOT_DIR/jira.tsv"
printf '[]\n' > "$TS_SNAPSHOT_DIR/prs.json"
printf -- '- 10:00 WRAPPED — primary ended\n' > "$tmp/owner.md"
for marker in PARKED-USAGE PARKED-BANK; do
    printf -- '- 10:00 LIVE\n- 10:20 %s — usage limit\n' "$marker" > "$tmp/parked.md"
    jq -nc --arg doc "$tmp/owner.md" --arg other "$tmp/parked.md" \
        '{doc:$doc,docs:[$doc,$other],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    ts_derive ACME-9001
    check "$marker second owner keeps the ticket In Progress" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'parked/D5/In Progress'
    check "$marker second owner is recorded as the lock holder" "$TS_OWNER_DOC" "$tmp/parked.md"
done

brief() {
    { [ "$1" = - ] || printf '> **Completes ticket:** %s\n\n' "$1"
      printf '## Results (newest at the bottom)\n- 10:00 WRAPPED — ended\n'; } > "$tmp/owner.md"
    jq -nc --arg doc "$tmp/owner.md" '{doc:$doc,docs:[$doc],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    ts_derive ACME-9001
}
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/lock-free.sh"
printf '#!/usr/bin/env bash\necho "status: HELD"; exit 11\n' > "$tmp/lock-held.sh"
printf '#!/usr/bin/env bash\necho "status: STALE-DEAD"; exit 12\n' > "$tmp/lock-dead.sh"
chmod +x "$tmp/lock-free.sh" "$tmp/lock-held.sh" "$tmp/lock-dead.sh"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-held.sh" brief no
check "11376 completes no, the wrapped owner still holds its lock: D6n derives To Do, one rule on every wrap" "$TS_RULE/$TS_DERIVED" 'D6n/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" brief no
check "10955 completes no, no live lock: D6n derives To Do" "$TS_RULE/$TS_DERIVED" 'D6n/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-dead.sh" brief no
check "10955 completes no, a STALE-DEAD lock is no live lock: D6n To Do" "$TS_RULE/$TS_DERIVED" 'D6n/To Do'
printf '#!/usr/bin/env bash\nexit 3\n' > "$tmp/lock-err.sh"; chmod +x "$tmp/lock-err.sh"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-err.sh" brief no
check "11376 completes no, a wrapped owner's lock answer is not read: D6n To Do" "$TS_RULE/$TS_DERIVED" 'D6n/To Do'
brief yes
check "completes yes: To Do" "$TS_RULE/$TS_DERIVED" 'D6/To Do'
brief -
check "no flag line: To Do" "$TS_RULE/$TS_DERIVED" 'D6/To Do'
printf 'ACME-9001\tTask\tIn Review\n' > "$TS_SNAPSHOT_DIR/jira.tsv"
brief no
check "completes no with Jira In Review: To Do" "$TS_RULE/$TS_DERIVED" 'D6/To Do'
printf 'ACME-9001\tTask\tIn Progress\n' > "$TS_SNAPSHOT_DIR/jira.tsv"

printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/lock-free.sh"
chmod +x "$tmp/lock-free.sh"
rbrief() {
    { printf '> **Completes ticket:** %s\n\n## Results (newest at the bottom)\n- 10:00 WRAPPED — ended\n' "$1"; } > "$tmp/rb.md"
    jq -nc --arg doc "$tmp/gone.md" --arg rb "$2" \
        '{doc:$doc,docs:[$doc],lock_seen:true,lock_gone_sweeps:1,prs:{}} | if $rb != "-" then .resume_brief = $rb else . end' \
        > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_derive ACME-9001
}
rbrief no "$tmp/rb.md"
check "9323 unreadable owner doc: the resume_brief says completes no, so D6n, and no live lock, so To Do" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6n/To Do'
rbrief no -
check "9323 unreadable owner doc, no resume_brief: D6 (control)" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
rbrief yes "$tmp/rb.md"
check "9323 unreadable owner doc, the resume_brief says completes yes: D6 (control)" "$TS_RULE/$TS_DERIVED" 'D6/To Do'
rbrief no "$tmp/missing-brief.md"
check "9323 unreadable owner doc, the resume_brief names an unreadable file: D6 (control)" "$TS_RULE/$TS_DERIVED" 'D6/To Do'

gonerec() {
    jq -nc --arg doc "$1" '{doc:$doc,docs:[$doc],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    TICKET_STATUS_QUEUE_LOCK="$2" ts_derive ACME-9001
}
mkdir -p "$tmp/bucket11376"
for gone in "$tmp/bucket11376/ACME-9001-N1-archived.md" "$tmp/vanished-11376/pa/ACME-9001-N2-relay.md"; do
    gonerec "$gone" "$tmp/lock-free.sh"
    check "11376 ${gone##*/}: a missing recorded doc with a free lock ends ownership" "$TS_WORKER_STATE/$TS_DERIVED" 'wrapped/To Do'
    ts_owner ACME-9001 >/dev/null
    check "11376 ${gone##*/}: the ticket has no owner" "$TS_OWNER_ANS" none
    check "11376 ${gone##*/}: ts_worker_state still reads it unknown, so the dispatcher holds an unreadable sibling doc" "$(TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_worker_state "$gone")" unknown
    gonerec "$gone" "$tmp/lock-held.sh"
    check "11376 ${gone##*/}: control, a held lock still owns the ticket" "$TS_RULE/$TS_DERIVED" 'D5/In Progress'
done

mkdir -p "$tmp/sdbin"
cat > "$tmp/sdbin/python3" <<'EOF'
#!/usr/bin/env bash
if [ -n "${SD_DOC:-}" ] && [ "${2##*/}" = fleet_runtime.py ] && [ "${3-}" = disposition ] && [ "${4-}" = "--doc=$SD_DOC" ]; then
    printf '%s\n' "$SD_WORD"
    exit 0
fi
exec "$SD_REAL_PYTHON" "$@"
EOF
chmod +x "$tmp/sdbin/python3"
SD_REAL_PYTHON=$(command -v python3)
export SD_REAL_PYTHON
launched_gone="$tmp/bucket11376/ACME-9001-N3-launched.md"
PATH="$tmp/sdbin:$PATH" SD_DOC="$launched_gone" SD_WORD='"launched"' gonerec "$launched_gone" "$tmp/lock-free.sh"
check "11376 a missing doc with a launched attempt and a free lock stays owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
printf '#!/usr/bin/env bash\nexit 3\n' > "$tmp/lock-err.sh"
chmod +x "$tmp/lock-err.sh"
sib() {
    local b="$tmp/sb.md"
    printf -- '- 10:00 WRAPPED — primary ended\n' > "$tmp/sa.md"
    printf -- '\n' > "$tmp/sc.md"
    if [ "${4:-}" = dir ]; then b="$tmp/sbdir.md"; mkdir -p "$b"; else printf -- '%s\n' "$2" > "$b"; fi
    [ "${4:-}" != unreadable ] || chmod 000 "$b"
    jq -nc --arg a "$tmp/sa.md" --arg b "$b" --arg c "${5:+$tmp/sc.md}" '{doc:$a,docs:([$a,$b] + (if $c == "" then [] else [$c] end)),prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    PATH="$tmp/sdbin:$PATH" SD_DOC="${1:+$b}" SD_WORD="$1" TICKET_STATUS_QUEUE_LOCK="${3:-$tmp/lock-free.sh}" ts_derive ACME-9001
    [ "${4:-}" != unreadable ] || chmod 644 "$b"
}
for word in pending committed unknown; do
    sib "\"$word\"" ''
    check "X07-3 a sibling whose attempt is $word keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
    check "X07-3 a sibling whose attempt is $word is the owner doc" "$TS_OWNER_DOC" "$tmp/sb.md"
done
sib '"pending"' '- 10:00 WRAPPED — sibling ended'
check "X07-3 a sibling with a pending attempt after its own wrap is not provably ended" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
sib '' ''
check "X07-3 control: a sibling with no attempt, no marker and a free lock leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
check "X07-3 control: and names no owner doc" "$TS_OWNER_DOC" ''
for word in legacy refused complete; do
    sib "\"$word\"" ''
    check "X07-3 control: a sibling with a $word disposition, no marker and a free lock leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
done
sib '' '- 10:00 WRAPPED — sibling ended'
check "X07-3 control: a sibling that wrapped itself leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
check "X07-3 control: a sibling that wrapped itself is no owner doc" "$TS_OWNER_DOC" ''
sib '"launched"' ''
check "X07-3 a sibling whose attempt is launched, with no marker and a free lock, keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
check "X07-3 a sibling whose attempt is launched, with no marker and a free lock, is the owner doc" "$TS_OWNER_DOC" "$tmp/sb.md"
sib '"launched"' '- 10:00 WRAPPED — sibling ended'
check "X07-3 control: a sibling whose attempt is launched and that wrapped itself leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
check "X07-3 control: a sibling whose attempt is launched and that wrapped itself is no owner doc" "$TS_OWNER_DOC" ''
sib '' '' "$tmp/lock-err.sh"
check "X07-3 a sibling whose lock read fails keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
check "X07-3 a sibling whose lock read fails is the owner doc" "$TS_OWNER_DOC" "$tmp/sb.md"
sib '' '- 10:00 WRAPPED — sibling ended' "$tmp/lock-err.sh"
check "X07-3 control: a sibling that wrapped itself leaves the primary's wrap whatever its lock read says" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
check "X07-3 control: a sibling that wrapped itself is no owner doc whatever its lock read says" "$TS_OWNER_DOC" ''
mkdir -p "$tmp/bk"
printf -- '- 10:00 WRAPPED — primary ended\n' > "$tmp/bk/ACME-9001-N1-a.md"
printf -- '- 10:00 LIVE — running\n' > "$tmp/bk/ACME-9001-N2-b.md"
jq -nc --arg a "$tmp/bk/ACME-9001-N1-a.md" '{doc:$a,docs:[$a],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-held.sh" ts_derive ACME-9001
check "11128 an unrecorded bucket sibling holding its lock keeps the ticket In Progress" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'live/D5/In Progress'
check "11128 the unrecorded sibling is the owner doc" "$TS_OWNER_DOC" "$tmp/bk/ACME-9001-N2-b.md"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_derive ACME-9001
check "11128 control: the same sibling with a free lock leaves the wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-err.sh" ts_derive ACME-9001
check "11128 an unrecorded bucket sibling whose lock read fails keeps the ticket In Progress" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'unknown/D5/In Progress'
rm -f "$tmp/bk/ACME-9001-N2-b.md"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-held.sh" ts_derive ACME-9001
check "11128 control: a single doc in the bucket still leaves the wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6/To Do'
printf x > "$tmp/probe-un.md"
chmod 000 "$tmp/probe-un.md"
if [ -r "$tmp/probe-un.md" ]; then un_ok=no; else un_ok=yes; fi
chmod 644 "$tmp/probe-un.md"
session_up() {
    WORKER_SESSION_DOC="$1" python3 -I -c 'import ctypes,time; ctypes.CDLL(None).prctl(15,b"claude",0,0,0); time.sleep(60)' &
    SESSION_PID=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(cat "/proc/$SESSION_PID/comm" 2>/dev/null)" != claude ] || break; sleep 0.1; done
}
session_down() { kill "$SESSION_PID" 2>/dev/null; wait "$SESSION_PID" 2>/dev/null; SESSION_PID=""; }
if [ -d /proc/self ]; then proc_ok=yes; else proc_ok=no; fi
for word in legacy refused complete; do
    sib "\"$word\"" '- 10:00 PARKED-USAGE — sibling parked'
    check "X07-3 a sibling with a $word attempt, a free lock and a PARKED-USAGE marker keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'parked/D5/In Progress/sb.md'
    for marker in LIVE READY BLOCKED; do
        if [ "$proc_ok" = no ]; then
            echo "SKIP - 10682 a sibling with a $word attempt, a free lock, a $marker marker and no session: no /proc to scan"
            continue
        fi
        sib "\"$word\"" "- 10:00 $marker — sibling working"
        check "10682 a sibling with a $word attempt, a free lock, a $marker marker and no live session does not own the ticket" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'
        session_up "$tmp/sb.md"
        sib "\"$word\"" "- 10:00 $marker — sibling working"
        session_down
        check "10682 control: a sibling with a $word attempt, a free lock, a $marker marker and a live session keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'unknown/D5/In Progress/sb.md'
    done
    sib "\"$word\"" '' '' dir
    check "X07-3 a sibling with a $word attempt, a free lock and a doc that is a directory keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'unknown/D5/In Progress/sbdir.md'
    if [ "$un_ok" = yes ]; then
        sib "\"$word\"" 'x' '' unreadable
        check "X07-3 a sibling with a $word attempt, a free lock and an unreadable doc keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'unknown/D5/In Progress/sb.md'
    else
        echo "SKIP - X07-3 a sibling with a $word attempt, a free lock and an unreadable doc keeps the ticket owned: this user reads a mode 000 file"
    fi
done
sib '"refused"' '- 10:00 WRAPPED — sibling ended'
check "X07-3 control: a sibling with a refused attempt and a WRAPPED marker leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'
sib '"complete"' '- 10:00 HALTED — out of budget'
check "X07-3 control: a sibling with a complete attempt and a HALTED marker leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'
sib '"launched"' '- 10:00 WRAPPED — sibling ended' '' '' any
check "X07-3 control: a launched sibling that wrapped itself leaves no sign behind for the next sibling (none, no marker, free lock)" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'
rt_sib() {
    local a="$tmp/rtb-$1/ACME-9001-N1-a.md" b="$tmp/rtb-$1/ACME-9001-N2-b.md" m="$tmp/rtb-$1/chief.fleet.json" fm="$HERE/../handover/chief-kit/fleet-manifest.sh"
    mkdir -p "$tmp/rtb-$1" "$tmp/rth-$1"
    printf -- '---\ndescription: a\n---\n> **Prior art:** none found (offline fixture)\n\n# a\n## Results\n- 10:00 WRAPPED — primary ended\n' > "$a"
    printf -- '---\ndescription: b\n---\n> **Prior art:** none found (offline fixture)\n\n# b\n## Results\n' > "$b"
    export HOME="$tmp/rth-$1" HIMMEL_FLEET_SLOTS="$tmp/rth-$1/slots" HIMMEL_POLICY_FOLLOWS_HOME=1
    bash "$fm" control init "$m" --target 2 >/dev/null 2>&1 || { printf 'fixture failed: control init'; return 0; }
    bash "$fm" add "$m" "$b" --lane native --pending >/dev/null 2>&1 || { printf 'fixture failed: add'; return 0; }
    bash "$fm" control set "$m" --mode active --expect-gen 1 >/dev/null 2>&1 || { printf 'fixture failed: control set'; return 0; }
    bash "$fm" runtime begin --doc "$b" --manifest "$m" --name b --attempt-id one --pid $$ >/dev/null 2>&1 || { printf 'fixture failed: begin'; return 0; }
    if [ "$1" = launched ]; then
        printf '#!/bin/bash\nexit 0\n' > "$tmp/rth-$1/ps"
        chmod +x "$tmp/rth-$1/ps"
        FLEET_LAUNCH_DOC="$b" FLEET_LAUNCH_MANIFEST="$m" FLEET_LAUNCH_ATTEMPT=one CADENCE_USAGE_LAUNCH=1 CADENCE_USAGE_WORKER=b \
            CADENCE_USAGE_CALLER_PID=$$ CADENCE_USAGE_LANE=native CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$tmp/rth-$1/missing-cache" \
            CADENCE_USAGE_LEDGER="$tmp/rth-$1/cadence.jsonl" FLEET_PS_CMD="$tmp/rth-$1/ps" FLEET_CAP_OK=1 HIMMEL_API_LANE=on \
            bash "$HERE/usage-preflight.sh" >/dev/null 2>&1 || { printf 'fixture failed: preflight'; return 0; }
        bash "$fm" runtime commit --doc "$b" --manifest "$m" --name b --attempt-id one --pid $$ >/dev/null 2>&1 || { printf 'fixture failed: commit'; return 0; }
        bash "$fm" runtime outcome --doc "$b" --manifest "$m" --name b --attempt-id one --pid $$ --phase launched >/dev/null 2>&1 || { printf 'fixture failed: outcome'; return 0; }
    fi
    [ "$(python3 -I "$HERE/fleet_runtime.py" disposition --doc="$b")" = "\"$1\"" ] || { printf 'fixture failed: phase'; return 0; }
    jq -nc --arg a "$a" --arg b "$b" '{doc:$a,docs:[$a,$b],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_derive ACME-9001
    printf '%s/%s/%s' "$TS_WORKER_STATE" "$TS_RULE" "$TS_DERIVED"
}
if [ "$proc_ok" = no ]; then
    echo "SKIP - X07-3 a sibling with a real managed attempt keeps the ticket owned (2 rows): fleet_runtime.py reads /proc, which macOS lacks"
else
    check "X07-3 a sibling with a real pending managed attempt keeps the ticket owned" "$(rt_sib pending)" 'unknown/D5/In Progress'
    check "X07-3 a sibling with a real launched managed attempt, a free lock and no marker keeps the ticket owned" "$(rt_sib launched)" 'unknown/D5/In Progress'
fi

tm() { printf -- '%s\n' "$@" > "$tmp/tm.md"; ts_marker_newest "$tmp/tm.md"; }
check "9323 a clean WRAPPED line is WRAPPED (control)" "$(tm '- 10:00 LIVE — x' '- 10:10 WRAPPED')" WRAPPED
check "9323 WRAPPED with trailing text is WRAPPED" "$(tm '- 10:00 LIVE — x' '- 10:10 WRAPPED all done, PR 12 merged')" WRAPPED
check "9323 HALTED with trailing text is HALTED" "$(tm '- 10:00 LIVE — x' '- 10:10 HALTED: out of budget')" HALTED
check "9323 a bold marker with trailing text is read" "$(tm '- 10:00 LIVE — x' '- 10:10 **HALTED** — out of budget')" HALTED
check "9323 a marker word glued to more letters is no marker" "$(tm '- 10:00 LIVE — x' '- 10:10 WRAPPEDX done')" LIVE
check "9323 a marker word later in the line is no marker" "$(tm '- 10:00 LIVE — x' '- 10:10 note: WRAPPED')" LIVE
printf -- '- 10:00 LIVE — x\n- 10:10 HALTED: out of budget\n' > "$tmp/tm.md"
check "9323 HALTED with trailing text reads as a wrapped owner (lock held)" "$(ts_worker_state "$tmp/tm.md")" wrapped

check "10673 a SUCCESSION after WRAPPED leaves WRAPPED the newest marker" "$(tm '- 10:00 LIVE — x' '- 22:30 WRAPPED — merged' '- 09:00 SUCCESSION accepted: AQ replaces AP')" WRAPPED
check "10673 a bus-adopt and a SUCCESSION after WRAPPED leave WRAPPED the newest marker" \
    "$(tm '- 10:00 LIVE — x' '- 22:30 WRAPPED — merged' '- 09:00 bus-adopt: adopted: d console AP → AQ [via anchor]' '- 09:00 SUCCESSION accepted: AQ replaces AP')" WRAPPED
check "10673 a SUCCESSION after HALTED leaves HALTED the newest marker" "$(tm '- 10:00 LIVE — x' '- 22:30 HALTED — out of budget' '- 09:00 SUCCESSION accepted: AQ replaces AP')" HALTED
check "10673 control: a SUCCESSION after LIVE is the newest marker" "$(tm '- 10:00 LIVE — x' '- 09:00 SUCCESSION accepted: AQ replaces AP')" SUCCESSION
check "10673 control: a LIVE after a SUCCESSION after WRAPPED is the newest marker" "$(tm '- 22:30 WRAPPED — merged' '- 09:00 SUCCESSION accepted: AQ replaces AP' '- 09:10 LIVE — resumed')" LIVE
printf -- '- 10:00 LIVE — x\n- 22:30 WRAPPED — merged\n- 09:00 bus-adopt: adopted: d console AP → AQ [via anchor]\n- 09:00 SUCCESSION accepted: AQ replaces AP\n' > "$tmp/tm.md"
check "10673 a WRAPPED doc with a later SUCCESSION and a free lock reads wrapped" "$(TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_worker_state "$tmp/tm.md")" wrapped
sib '' "$(printf -- '- 10:00 LIVE — x\n- 22:30 WRAPPED — merged\n- 09:00 SUCCESSION accepted: AQ replaces AP')"
check "10673 a sibling that wrapped before a SUCCESSION leaves the primary's wrap" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'

n5870="$(printf -- '# ACME-9001 — abandoned worker\n\n## Results (newest at the bottom)\n- 09:10 LIVE — started\n- 11:40 FINDING — a question\n- 11:55 RESOLVED — ruling received\n- 12:30 LIVE — still working')"
if [ "$proc_ok" = yes ]; then
    sib '' "$n5870"
    check "10682 an abandoned sibling (newest LIVE, never wrapped, free lock, no session) does not own the ticket" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'wrapped/D6/To Do/'
    printf 'ACME-9001\tTask\tIn Progress\n' > "$TS_SNAPSHOT_DIR/jira.tsv"
    printf '> **Completes ticket:** no\n\n## Results (newest at the bottom)\n- 10:00 WRAPPED — primary ended\n' > "$tmp/sa-no.md"
    printf -- '%s\n' "$n5870" > "$tmp/sb.md"
    jq -nc --arg a "$tmp/sa-no.md" --arg b "$tmp/sb.md" '{doc:$a,docs:[$a,$b],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" ts_derive ACME-9001
    check "10682 an abandoned sibling beside a completes-no primary keeps D6n, not D5" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED" 'wrapped/D6n/To Do'
    session_up "$tmp/sb.md"
    sib '' "$n5870"
    session_down
    check "10682 control: the same sibling with a live session keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'unknown/D5/In Progress/sb.md'
else
    echo "SKIP - 10682 an abandoned sibling does not own the ticket: no /proc to scan"
fi
sib '' "$n5870" "$tmp/lock.sh"
check "10682 control: the same sibling with its lock held keeps the ticket owned" "$TS_WORKER_STATE/$TS_RULE/$TS_DERIVED/${TS_OWNER_DOC##*/}" 'live/D5/In Progress/sb.md'

hd="$tmp/hard"
mkdir -p "$hd/-state/workers"
for f in -f -- plain; do
    printf '> **Completes ticket:** no\n\n## Results (newest at the bottom)\n- 10:10 WRAPPED — ended\n' > "$hd/$f"
done
rk=ACME-9001
printf '{"doc":"in-the-record"}\n' > "$hd/-state/workers/$rk.json"
check "9323 a plain relative doc path is read (control)" "$(cd "$hd" && ts_marker_newest plain </dev/null)" WRAPPED
check "9323 a doc path -f is read as a file" "$(cd "$hd" && ts_marker_newest -f </dev/null)" WRAPPED
check "9323 a doc path -- is read as a file" "$(cd "$hd" && ts_marker_newest -- </dev/null)" WRAPPED
check "9323 a plain relative brief is read (control)" "$(cd "$hd" && _ts_brief_completes_no plain </dev/null; echo $?)" 0
check "9323 a brief path -f is read as a file" "$(cd "$hd" && _ts_brief_completes_no -f </dev/null; echo $?)" 0
check "9323 a brief path -- is read as a file" "$(cd "$hd" && _ts_brief_completes_no -- </dev/null; echo $?)" 0
check "9323 a record under a state dir named -state is read" \
    "$(cd "$hd" && TICKET_STATUS_STATE_DIR=-state ts_record_read "$rk" </dev/null && jq -r '.doc' <<<"$TS_REC")" in-the-record

for jstatus in "To Do" "In Progress"; do
    printf 'ACME-9001\tTask\t%s\n' "$jstatus" > "$TS_SNAPSHOT_DIR/jira.tsv"
    jq -nc '{prs:{"7":{head:"abc",ci:"green",red_latch:false,open:false}}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    ts_derive ACME-9001
    check "never had a worker, closed PRs only, Jira $jstatus: D7 no-write, not D5" "$TS_RULE/$TS_DERIVED" 'D7/no-write'
done

nodoc() {
    printf 'ACME-9001\tTask\t%s\n' "$1" > "$TS_SNAPSHOT_DIR/jira.tsv"
    printf '%s' "$2" > "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
    jq -nc '{prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    ts_derive ACME-9001
}
nd_partial='{"ts":"2026-11-19T21:18:00Z","event":"merge","key":"ACME-9001","pr":"21","repo":"octo/repo","contract":"no","result":"noop"}'
nodoc "IN CI" "$nd_partial"$'\n'
check "10538 no worker doc, a contract=no merge row, Jira IN CI: D5c, not D7, and no lock, so To Do (10955)" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
nodoc "IN CI" '{"ts":"2026-11-19T21:18:00Z","event":"merge","key":"ACME-9001","pr":"21","repo":"octo/repo","contract":"no","result":"noop","remainder":"owed","owed":"chief","owed_due":"2026-11-22"}'$'\n'
check "10538 no worker doc, a contract=no merge row whose remainder names its owner, Jira IN CI: D5d To Do" "$TS_RULE/$TS_DERIVED/$TS_D5D_OWNER" 'D5d/To Do/chief by 2026-11-22'
for jstatus in "To Do" "In Progress" "In Review"; do
    nodoc "$jstatus" "$nd_partial"$'\n'
    check "10538 no worker doc, a contract=no merge row, Jira $jstatus: skip D7, a hand-set status is never moved" "$TS_RESULT/$TS_RULE/$TS_DERIVED" 'skip/D7/no-write'
done
nodoc "In Progress" '{"ts":"2026-11-19T21:18:00Z","event":"merge","key":"ACME-9001","pr":"21","repo":"octo/repo","contract":"no","result":"noop","remainder":"owed","owed":"chief","owed_due":"2026-11-22"}'$'\n'
check "10538 no worker doc, a contract=no merge row whose remainder names its owner, Jira In Progress: skip D7, not D5d To Do" "$TS_RESULT/$TS_RULE/$TS_DERIVED" 'skip/D7/no-write'
nodoc "IN CI" '{"ts":"t","event":"sweep","key":"ACME-9001","result":"moved","rule":"D5c","stage":"merged-no-row","merged_pr":"31"}'$'\n'
check "10538 no worker doc, no merge row, a logged merged-no-row PR, Jira IN CI: D5c with stage merged-no-row" "$TS_RULE/$TS_DERIVED/$TS_STAGE/$TS_MERGED_PR" 'D5c/To Do/merged-no-row/31'
nodoc "IN CI" '{"ts":"t","event":"sweep","key":"ACME-9001","result":"moved","rule":"D5d","stage":"merged-no-row","merged_pr":"31","owner":"ACME-9002"}'$'\n'
check "10538 no worker doc, no merge row, a logged merged-no-row PR whose owner is logged, Jira IN CI: D5d with stage merged-no-row" "$TS_RULE/$TS_DERIVED/$TS_STAGE/$TS_D5D_OWNER" 'D5d/To Do/merged-no-row/ACME-9002'
for jstatus in "To Do" "In Progress" "IN CI"; do
    nodoc "$jstatus" ''
    check "10538 control: no PR, no worker doc, no merge row, Jira $jstatus: skip D7" "$TS_RESULT/$TS_RULE/$TS_DERIVED" 'skip/D7/no-write'
done
# shellcheck disable=SC2329  # the stubs below stand in for the lib's readers that ts_derive calls
live_nodoc() { (
    unset TS_SNAPSHOT_DIR
    : > "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
    jq -nc '{prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9001.json"
    ts_read_jira() { TS_J_STATUS="IN CI"; TS_J_TYPE=Task; }
    ts_scan_gate() { return 0; }
    ts_read_prs() { TS_PRS=""; }
    _ts_gh() { [ "$1 $2" = "pr list" ] && [ -n "${LIVE_GH+x}" ] || return 1; printf '%s\n' "$LIVE_GH"; }
    ts_derive ACME-9001
    printf '%s/%s/%s/%s/%s' "$TS_RESULT" "$TS_RULE" "$TS_DERIVED" "$TS_STAGE" "$TS_MERGED_PR"
) }
check "10538 no worker doc, no merge row, a merged PR found by the title search, Jira IN CI: D5c with stage merged-no-row" \
    "$(LIVE_GH='[{"number":31,"title":"fix(x): [ACME-9001] y"}]' live_nodoc)" '/D5c/To Do/merged-no-row/31'
check "10538 no worker doc, the merged-PR list unreadable: a miss, not D7" "$(live_nodoc)" 'miss//no-write/gh/'
check "10538 control: no worker doc, no merged PR in the title search: skip D7" "$(LIVE_GH='[]' live_nodoc)" 'skip/D7/no-write//'
check "10538 control: no worker doc, a merged PR whose first key is another ticket: skip D7" \
    "$(LIVE_GH='[{"number":32,"title":"fix(x): [ACME-9002] [ACME-9001] y"}]' live_nodoc)" 'skip/D7/no-write//'
rm -f "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
printf 'ACME-9001\tTask\tIn Progress\n' > "$TS_SNAPSHOT_DIR/jira.tsv"

owed_merge() {
    printf '{"ts":"2026-11-15T10:00:00Z","event":"merge","key":"ACME-9001","pr":"21","repo":"octo/repo","contract":"no","result":"noop","remainder":"owed","owed":"%s","owed_due":"%s"}\n' "$1" "$2" \
        > "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
    brief no
}
owed_merge chief 2026-11-22
check "10194 an owed-to-chief partial leaves In Progress: D5d To Do" "$TS_RULE/$TS_DERIVED" 'D5d/To Do'
check "10194 the owner names who and the due date" "$TS_D5D_OWNER" 'chief by 2026-11-22'
owed_merge operator 2026-11-29
check "10194 an owed-to-operator partial: D5d with the operator named" "$TS_RULE/$TS_D5D_OWNER" 'D5d/operator by 2026-11-29'
owed_merge proof 2026-11-29
check "11931 an executable proof partial keeps In Progress, with the actual proof owner" "$TS_RULE/$TS_DERIVED/$TS_D5D_OWNER" 'D5d/In Progress/proof by 2026-11-29'
printf 'ACME-9001\tTask\tIn Review\n' > "$TS_SNAPSHOT_DIR/jira.tsv"
ts_derive ACME-9001
check "11931 control: a proof partial not In Progress still derives To Do" "$TS_RULE/$TS_DERIVED" 'D5d/To Do'
printf 'ACME-9001\tTask\tIn Progress\n' > "$TS_SNAPSHOT_DIR/jira.tsv"
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" owed_merge chief not-a-date
check "10194 an owed row with no valid due date stays D5c (no live lock: To Do, 10955)" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" owed_merge 'chief;x' 2026-11-22
check "10194 an owed row whose owner is not chief or operator stays D5c (no live lock: To Do, 10955)" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-held.sh" owed_merge chief not-a-date
check "11376 D5c whose wrapped owner still holds its lock derives To Do" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" owed_merge chief not-a-date
check "10955 D5c with no live lock derives To Do" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
TICKET_STATUS_QUEUE_LOCK="$tmp/lock-err.sh" owed_merge chief not-a-date
check "11376 D5c: a wrapped owner's lock answer is not read: To Do" "$TS_RULE/$TS_DERIVED" 'D5c/To Do'
rm -f "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
opaths() { printf '## Ticket coverage\n- a: done\n- %s: owed → %s by 2026-11-22\n' "$1" "${2:-chief}" | ts_owed_chief_paths "$HERE/pr_remainder.py" K-1 | cut -f1; }
check "10194 a bare file name is a repo path" "$(opaths 'the INTAKE age (tick.sh, held)')" 'tick.sh'
check "10194 a dot-relative file is a repo path" "$(opaths 'run ./tick.sh and ../lib/x.py')" '../lib/x.py, ./tick.sh'
check "10194 a relative directory is a repo path" "$(opaths 'part B under scripts/handover/chief-kit/')" 'scripts/handover/chief-kit/'
check "10194 absolute and home paths are not" "$(opaths 'set /etc/himmel/x.json and ~/.codex/config.toml')" ''
check "10194 versions, dates and and/or are not" "$(opaths 'v1.1.3 tag and node 26.13.1, and/or w/ the fix')" ''
check "10194 an operator line is not checked" "$(opaths 'run scripts/lib/x.sh' operator)" ''
check "10194 an owed line under a ### heading is not an owed line" \
    "$(printf '## Ticket coverage\n- a: done\n### More\n- tick.sh: owed → chief by 2026-11-22\n' | ts_owed_chief_paths "$HERE/pr_remainder.py" K-1 | cut -f1)" ''
printf '## Ticket coverage\n- tick.sh: owed → chief by 2026-11-22\n' | ts_owed_chief_paths "$tmp/no-reader.py" K-1 >/dev/null
check "10194 a missing reader is rc 3, never read as no path" "$?" 3

cat > "$tmp/mrgh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$MRGH_LOG"
case "$3" in 11) echo "OPEN 0000000000000000000000000000000000000011" ;; 12) echo "MERGED 0000000000000000000000000000000000000012" ;; 13) echo "MERGED 0000000000000000000000000000000000000013" ;; 14) echo "MERGED ffffffffffffffffffffffffffffffffffffffff" ;;
    16) case "$*" in *"--repo owner/r16"*) echo "MERGED 0000000000000000000000000000000000000016" ;; *) echo "OPEN 0000000000000000000000000000000000000016" ;; esac ;; *) exit 1 ;; esac
EOF
export MRGH_LOG="$tmp/mrgh.log"
chmod +x "$tmp/mrgh"
export MERGE_ROWS_GH="$tmp/mrgh"
log="$tmp/mr.jsonl"
mrow() {
    printf '{"ts":"t","event":"merge","key":"%s","pr":"%s","head":"%s","contract":"%s","result":"%s","stage":"%s"}\n' "$@" >> "$log"
}
: > "$log"
mrow ACME-9101 11 0000000000000000000000000000000000000011 yes pending pre-merge
mrow ACME-9102 12 0000000000000000000000000000000000000012 yes pending pre-merge
mrow ACME-9103 13 0000000000000000000000000000000000000013 yes pending pre-merge
printf '{"ts":"t","event":"merge","key":"ACME-9103","pr":"13","head":"0000000000000000000000000000000000000013","result":"not-merged","stage":"merge-failed"}\n' >> "$log"
mrow ACME-9104 14 h14 yes pending pre-merge
mrow ACME-9105 15 h15 no pending pre-merge
mrow ACME-9105 15 h15 no noop ""
mrow ACME-9108 17 h17 yes pending pre-merge
printf '{"ts":"t","event":"merge","key":"ACME-9108","pr":"17","head":"h17","result":"moved"}\n' >> "$log"
printf 'not json\n' >> "$log"
check "merge-rows: a pre-merge row whose PR is open is dropped" "$(ts_merge_rows "$log" | grep -c '"pr":"11"')" 0
check "merge-rows: one whose PR GitHub reports MERGED at its head is kept" "$(ts_merge_rows "$log" | grep -c '"pr":"12"')" 1
check "merge-rows: one followed by a not-merged row is dropped (GitHub would say MERGED), leaving only the not-merged row" "$(ts_merge_rows "$log" | grep -c '"pr":"13"')" 1
check "merge-rows: and GitHub was not asked about it" "$(grep -c 'pr view 13 ' "$MRGH_LOG")" 0
check "merge-rows: one merged at another head than the row's is dropped" "$(ts_merge_rows "$log" | grep -c '"pr":"14"')" 0
check "merge-rows: one a later merge row of the same PR and head follows is kept with that row" "$(ts_merge_rows "$log" | grep -c '"pr":"15"')" 2
check "merge-rows: a later contract-less merge row (an older funnel's derive row) does not confirm the pre-merge row" "$(ts_merge_rows "$log" | grep -c '"pr":"17".*"stage":"pre-merge"')" 0
check "merge-rows: an unparseable line passes through" "$(ts_merge_rows "$log" | grep -c 'not json')" 1
export TICKET_STATUS_STATE_DIR="$tmp/mrstate"
mkdir -p "$TICKET_STATUS_STATE_DIR"
cp "$log" "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
ts_done_pending ACME-9101; check "merge-rows: ts_done_pending ignores an open PR's pre-merge row" "$?" 1
ts_done_pending ACME-9102; check "merge-rows: ts_done_pending counts a pre-merge row of a merged PR" "$?" 0
ts_done_pending ACME-9103; check "merge-rows: ts_done_pending ignores a not-merged PR" "$?" 1
ts_partial_merge ACME-9105; check "merge-rows: ts_partial_merge reads the row that followed the pre-merge row" "$?" 0
printf '{"ts":"t","event":"merge","key":"ACME-9106","pr":"16","head":"0000000000000000000000000000000000000016","repo":"owner/r16","contract":"yes","result":"pending","stage":"pre-merge"}\n' > "$tmp/repo.jsonl"
printf '{"ts":"t","event":"merge","key":"ACME-9107","pr":"16","head":"0000000000000000000000000000000000000016","repo":"owner/other","contract":"yes","result":"pending","stage":"pre-merge"}\n' >> "$tmp/repo.jsonl"
check "merge-rows: the read names the row's repo, so a same-numbered PR elsewhere is not credited" "$(ts_merge_rows "$tmp/repo.jsonl" | grep -cE '"key":"[A-Z]+-910(6|7)"')" 1
check "merge-rows: and only the row of the repo that merged is kept" "$(ts_merge_rows "$tmp/repo.jsonl" | grep -c 'owner/r16')" 1
: > "$MRGH_LOG"
check "merge-rows: a spent read budget asks GitHub nothing and counts no unproven row" "$(MERGE_ROWS_BUDGET_SECS=0 ts_merge_rows "$tmp/repo.jsonl" 2>/dev/null | wc -l | tr -d ' ')" 0
check "merge-rows: and the budget run made no GitHub call" "$(wc -l < "$MRGH_LOG" | tr -d ' ')" 0
_TS_LIB_DIR="$tmp/nolib" ts_partial_merge ACME-9105; check "merge-rows: ts_partial_merge reports rc 2, not no-partial, when the filter cannot run" "$?" 2
_TS_LIB_DIR="$tmp/nolib" ts_done_pending ACME-9102; check "merge-rows: ts_done_pending reports an unreadable state (rc 2) when the filter cannot run" "$?" 2

mkdir -p "$tmp/countlib"
cat > "$tmp/countlib/merge-rows-effective.py" <<'EOF'
import os, runpy
with open(os.environ["MRC_LOG"], "a") as f:
    f.write("run\n")
runpy.run_path(os.environ["MRC_REAL"], run_name="__main__")
EOF
export MRC_LOG="$tmp/mrc.log" MRC_REAL="$_TS_LIB_DIR/merge-rows-effective.py"
: > "$MRC_LOG"
cl_all() {
    local k out=""
    for k in "$@"; do
        _TS_LIB_DIR="$tmp/countlib" ts_done_pending "$k"; out="$out$?"
        _TS_LIB_DIR="$tmp/countlib" ts_partial_merge "$k"; out="$out$?"
        _TS_LIB_DIR="$tmp/countlib" ts_has_merge_row "$k"; out="$out$?"
    done
    printf '%s' "$out"
}
ans=$(cl_all ACME-9101 ACME-9102 ACME-9105)
check "9436: the answers over the counting filter are right: 9101 none, 9102 done-pending + a row, 9105 partial + a row" "$ans" "111010100"
check "9436: nine merge-row questions over one unchanged log run the filter once" "$(wc -l < "$MRC_LOG" | tr -d ' ')" 1
printf '{"ts":"t","event":"merge","key":"ACME-9190","pr":"90","head":"h90","contract":"yes","result":"moved","stage":"x"}\n' >> "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
_TS_LIB_DIR="$tmp/countlib" ts_has_merge_row ACME-9190; check "9436: a log that grew since the last read is read again and the new row seen" "$?:$(wc -l < "$MRC_LOG" | tr -d ' ')" "0:2"
sed 's/ACME-9190/ACME-9191/' "$TICKET_STATUS_STATE_DIR/status-events.jsonl" > "$TICKET_STATUS_STATE_DIR/status-events.new"
mv "$TICKET_STATUS_STATE_DIR/status-events.new" "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
_TS_LIB_DIR="$tmp/countlib" ts_has_merge_row ACME-9190; a=$?
_TS_LIB_DIR="$tmp/countlib" ts_has_merge_row ACME-9191; b=$?
check "9436: a log replaced by a file of the same size is read again, not served from the cache" "$a$b:$(wc -l < "$MRC_LOG" | tr -d ' ')" "10:3"

NOW=1794139200
export TICKET_STATUS_NOW=$NOW
iso_at() {
    local e=$((NOW - $1))
    date -u -d "@$e" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$e" +%Y-%m-%dT%H:%M:%SZ
}
ODUE=$(date -u -d "@$((NOW + 86400))" +%Y-%m-%d 2>/dev/null || date -u -r "$((NOW + 86400))" +%Y-%m-%d)
OK=ACME-9301
OD="$tmp/odocs"
export TICKET_STATUS_STATE_DIR="$tmp/ostate" TS_SNAPSHOT_DIR="$tmp/osnap" TS_EVENT=sweep
olog="$TICKET_STATUS_STATE_DIR/status-events.jsonl"
mkdir -p "$TS_SNAPSHOT_DIR"
printf '%s\tTask\tIn Progress\n' "$OK" > "$TS_SNAPSHOT_DIR/jira.tsv"
printf '[]\n' > "$TS_SNAPSHOT_DIR/prs.json"
cat > "$tmp/plock.sh" <<'EOF'
#!/usr/bin/env bash
case "$(basename "$2")" in p.md) v=${LK_P:-} ;; a.md) v=${LK_A:-} ;; b.md) v=${LK_B:-} ;; *) v= ;; esac
rc=11 st=FRESH
[ -z "$v" ] || read -r rc st <<<"$v"
[ "$rc" = 0 ] && { echo free; exit 0; }
printf '{\n  "heartbeat": "%s"\n}\nstatus: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$st"
exit "$rc"
EOF
chmod +x "$tmp/plock.sh"
export TICKET_STATUS_QUEUE_LOCK="$tmp/plock.sh"

OLEGACY="LEGACY-5"
OEXEMPT="UNSEEN HELD-STALE"
check "ts_owner: the LEGACY list names one shape (the other four derive To Do since 11376)" "$(echo "$OLEGACY" | wc -w | tr -d ' ')" 1
check "ts_owner: the exemption list names the two" "$OEXEMPT" "UNSEEN HELD-STALE"

ocell() {
    rm -rf "$TICKET_STATUS_STATE_DIR" "$OD"
    mkdir -p "$TICKET_STATUS_STATE_DIR/workers" "$OD"
    unset LK_P LK_A LK_B
    _TS_MI_SIG=""
    unset TS_OWNER_HELD TS_OWNER_ROWS
}
odoc() {
    local f=$1 flag=$2 b
    shift 2
    {
        [ "$flag" = - ] || printf '> **Completes ticket:** %s\n\n' "$flag"
        printf '## Results (newest at the bottom)\n'
        for b in "$@"; do printf -- '%s\n' "$b"; done
    } > "$f"
}
orec() {
    local x=$1 dl
    shift
    dl=$(printf '%s\n' "$@" | jq -Rnc '[inputs]')
    jq -nc --argjson x "$x" --argjson dl "$dl" --arg d "$1" --arg t "$(iso_at 60)" \
        '{doc: $d, docs: $dl, prs: {}, last_event_ts: $t} + $x' > "$TICKET_STATUS_STATE_DIR/workers/$OK.json"
}
olock() { case "$(basename "$1")" in p.md) export LK_P="$2 $3" ;; a.md) export LK_A="$2 $3" ;; b.md) export LK_B="$2 $3" ;; esac; }
empty='{}'
orow() {
    jq -nc --arg ts "$(iso_at "$1")" --arg e "$2" --arg k "$OK" --arg r "$3" --arg rule "$4" --argjson x "${5:-$empty}" \
        '{ts: $ts, event: $e, key: $k, result: $r} + (if $rule == "-" then {} else {rule: $rule} end) + $x' >> "$olog" || { echo "FAIL - fixture: orow jq failed ($*)"; exit 1; }
}
omerge() {
    local m
    m="$(jq -nc --argjson x "${3:-$empty}" --arg c "$2" '{pr: "41", head: "h41", contract: $c, stage: "x"} + $x')" || { echo "FAIL - fixture: omerge jq failed ($*)"; exit 1; }
    orow "$1" merge moved - "$m"
}
olive() { odoc "$OD/p.md" - '- 10:00 LIVE — x'; orec '{"lock_seen":true}' "$OD/p.md"; }
oparked() { odoc "$OD/p.md" - '- 10:00 LIVE — x' '- 10:20 PARKED-USAGE — limit'; orec '{"lock_seen":true}' "$OD/p.md"; }
owrap() { odoc "$OD/p.md" "$1" '- 10:00 WRAPPED — x'; orec '{"lock_seen":true}' "$OD/p.md"; }
oans() {
    ts_owner "$OK" | awk -F'\t' '$1 == "worker" { print "worker:" $2; next } $1 == "awaiting" { print "awaiting:" $2 ":" $5 ":" $3; next } { print $1 }'
}
ochk() {
    local ans need="" ok=0
    ts_derive "$OK"
    ans=$(oans)
    case "$ans" in
        none) [ "$TS_DERIVED" != "In Progress" ] || need=legacy ;;
        worker:*)
            if [ "$TS_LOCK_DEAD" = no ] && { [ "$TS_WORKER_STATE" = IDLE-HELD ] || [ "$TS_WORKER_STATE" = parked ]; }; then need=HELD-STALE
            elif [ "$TS_LOCK_HELD" = no ] && [ "$TS_LOCK_SEEN" = false ] && [ "$TS_DERIVED" = "In Progress" ]; then need=UNSEEN
            fi ;;
    esac
    case "$need" in
        legacy) case " $OLEGACY " in *" ${3:-} "*) ok=1 ;; esac ;;
        '') [ -z "${3:-}" ] && ok=1 ;;
        *) if [ "${3:-}" = "$need" ]; then case " $OEXEMPT " in *" $need "*) ok=1 ;; esac; fi ;;
    esac
    check "ts_owner $1: answers" "$ans" "$2"
    check "ts_owner $1: and its none or exemption is listed (${need:-no})" "$ok" 1
}

ocell; olive; ochk "W1 live" "worker:live"
ocell; olive; olock "$OD/p.md" 0 -; ochk "W2 lock gone once" "worker:unknown"
ocell; olive; orec '{"lock_seen":true,"lock_gone_sweeps":1}' "$OD/p.md"; olock "$OD/p.md" 0 -; ochk "W3 lock gone twice (wrapped, D6 To Do)" none
ocell; owrap -; ochk "W4 WRAPPED bullet (D6 To Do)" none
ocell; olive; orec '{"lock_seen":false}' "$OD/p.md"; olock "$OD/p.md" 0 -; ochk "W5 never-seen lock" "worker:unknown" UNSEEN
ocell; odoc "$OD/p.md" -; orec '{"lock_seen":true}' "$OD/p.md"; ochk "W6 held lock, doc with no bullet" "worker:unknown"
ocell; olive; olock "$OD/p.md" 12 STALE; ochk "W7 rc 12 STALE" "worker:IDLE-HELD" HELD-STALE
check "ts_owner W7: the lock is not proven dead" "$TS_LOCK_DEAD" no
ocell; olive; olock "$OD/p.md" 12 STALE-DEAD; ochk "W8 rc 12 STALE-DEAD" none LEGACY-5
check "ts_owner W8: the lock is proven dead" "$TS_LOCK_DEAD" yes
ocell; oparked; ochk "W9 parked, FRESH lock" "worker:parked"
check "ts_owner W9: no dead-lock reading" "$TS_LOCK_DEAD" ""
ocell; oparked; olock "$OD/p.md" 12 STALE; ochk "W10 parked, rc 12 STALE" "worker:parked" HELD-STALE
check "ts_owner W10: the lock is not proven dead" "$TS_LOCK_DEAD" no
ocell; oparked; olock "$OD/p.md" 12 STALE-DEAD; ochk "W11 parked, rc 12 STALE-DEAD" none LEGACY-5
check "ts_owner W11: the lock is proven dead" "$TS_LOCK_DEAD" yes
ocell; oparked; orec '{"lock_seen":false}' "$OD/p.md"; olock "$OD/p.md" 0 -; ochk "W16 parked over a free lock never seen held" "worker:parked" UNSEEN

HOLDROW='{"owner":"operator","reason":"r"}'
OWEDROW='{"remainder":"owed","owed":"operator","owed_due":"'$ODUE'"}'
for w in W8 W11; do
    ocell; if [ "$w" = W8 ]; then olive; else oparked; fi; olock "$OD/p.md" 12 STALE-DEAD
    orow 1800 hold moved - "$HOLDROW"; TS_OWNER_HELD=yes
    ochk "$w with a labelled hold" "awaiting:operator:hold:$(iso_at 1800)"
    check "ts_owner $w with a hold: the lock is proven dead" "$TS_LOCK_DEAD" yes
    ocell; if [ "$w" = W8 ]; then olive; else oparked; fi; olock "$OD/p.md" 12 STALE-DEAD
    omerge 1800 no "$OWEDROW"
    ochk "$w with an owed merge row" "awaiting:operator:owed:$(iso_at 1800)"
    check "ts_owner $w with an owed row: the lock is proven dead" "$TS_LOCK_DEAD" yes
done

ocell; odoc "$OD/p.md" - '- 10:00 WRAPPED — x'; odoc "$OD/a.md" - '- 10:00 LIVE — x'; odoc "$OD/b.md" - '- 10:00 LIVE — x'
orec '{"lock_seen":true}' "$OD/p.md" "$OD/a.md" "$OD/b.md"; olock "$OD/a.md" 12 STALE-DEAD
ochk "W14 .docs [A dead, B live]" none LEGACY-5
check "ts_owner W14: the owner doc is A" "$TS_OWNER_DOC" "$OD/a.md"
check "ts_owner W14: and its lock is proven dead" "$TS_LOCK_DEAD" yes
ocell; odoc "$OD/p.md" - '- 10:00 WRAPPED — x'; odoc "$OD/a.md" - '- 10:00 LIVE — x'; odoc "$OD/b.md" - '- 10:00 LIVE — x'
orec '{"lock_seen":true}' "$OD/p.md" "$OD/b.md" "$OD/a.md"; olock "$OD/a.md" 12 STALE-DEAD
ochk "W15 .docs [B live, A dead]" "worker:live"

d6n() { owrap no; }
ocell; d6n; orow 7200 wrapped noop D6n; orow 60 sweep noop D6n
ochk "D10 no anchor row, D6n rows only" "awaiting:chief:d6n:$(iso_at 7200)"
ocell; d6n; orow 100000 live noop D5; orow 7200 wrapped noop D6n; orow 60 sweep noop D6n
ochk "D1 park present" "awaiting:chief:d6n:$(iso_at 7200)"
ocell; d6n; orow 3600 wrapped moved D6n
ochk "D2 the moved anchor carries the rule" "awaiting:chief:d6n:$(iso_at 3600)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 pr-open moved D5
ochk "D3 an anchor of another rule after the last D6n row" none
ocell; d6n; orow 90000 wrapped noop D6n; orow 7200 live skip RM; orow 7200 live disabled -; orow 7200 sweep deferred - '{"stage":"lock"}'; orow 7200 sweep noop D5; orow 60 sweep noop D6n
ochk "D4 a run interrupted by rows that are no anchor" "awaiting:chief:d6n:$(iso_at 90000)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold moved - "$HOLDROW"; orow 60 sweep noop D6n; TS_OWNER_HELD=yes
ochk "D5 a labelled hold newer than the park" "awaiting:operator:hold:$(iso_at 3600)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold moved - "$HOLDROW"; orow 60 sweep noop D6n
ochk "D6 the same hold without the label" "awaiting:chief:d6n:$(iso_at 7200)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold miss - "$HOLDROW"; TS_OWNER_HELD=yes
ochk "D7 a hold that missed" "awaiting:chief:d6n:$(iso_at 7200)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold moved - "$HOLDROW"; orow 1800 hold-release moved -; TS_OWNER_HELD=yes
ochk "D8 a hold, then a release" "awaiting:chief:d6n:$(iso_at 7200)"
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold moved - '{"owner":"Bad Who","reason":"r"}'; TS_OWNER_HELD=yes
ochk "D9 a hold whose owner fails the pattern" "awaiting:chief:d6n:$(iso_at 7200)"

ocell; owrap yes; ochk "B1 brief yes (D6 To Do)" none
ocell; owrap -; ochk "B2 brief none (D6 To Do)" none
ocell; owrap -; omerge 7200 yes; ochk "Y1 contract yes, brief none (D6 To Do)" none
ocell; d6n; omerge 100000 yes; orow 7200 wrapped noop D6n; orow 60 sweep noop D6n
ochk "Y2 contract yes, brief no, a park after the merge row" "awaiting:chief:d6n:$(iso_at 7200)"

ocell; owrap -; omerge 7200 no "$OWEDROW"; orow 3600 hold moved - "$HOLDROW"; TS_OWNER_HELD=yes
ochk "R14 an owed row and a newer labelled hold" "awaiting:operator:hold:$(iso_at 3600)"
ocell; owrap -; orow 7200 hold moved - "$HOLDROW"; omerge 3600 no "$OWEDROW"; TS_OWNER_HELD=yes
ochk "R15 a labelled hold, then a newer owed row" "awaiting:operator:owed:$(iso_at 3600)"
ocell; owrap -; omerge 7200 no; ochk "R1 remainder field absent" none
ocell; owrap -; omerge 7200 no '{"remainder":"none"}'; ochk "R2 remainder none" none
ocell; owrap -; omerge 7200 no '{"remainder":"handed-off"}'; ochk "R3 remainder handed-off" none
ocell; owrap -; omerge 7200 no "$OWEDROW"; ochk "R4 remainder owed" "awaiting:operator:owed:$(iso_at 7200)"
r5() { owrap -; omerge 100000 no '{"remainder":"remaining"}'; orow 7200 wrapped noop D5c; orow 60 sweep noop D5c; }
ocell; r5; ochk "R5 remaining, park present" "awaiting:chief:resume:$(iso_at 7200)"
ocell; owrap -; omerge 100000 no '{"remainder":"remaining"}'; orow 3600 wrapped moved D5c
ochk "R6 remaining, a moved D5c anchor with nothing after it" "awaiting:chief:resume:$(iso_at 3600)"
ocell; owrap -; orow 100000 wrapped noop D5c; omerge 7200 no '{"remainder":"remaining"}'; ochk "R7 remaining, no D5c row at or after the merge row" none
ocell; owrap -; omerge 100000 no '{"remainder":"remaining"}'; orow 90000 wrapped noop D5c; orow 7200 live skip RM; orow 7200 live disabled -; orow 7200 sweep deferred - '{"stage":"lock"}'; orow 7200 sweep noop D5; orow 60 sweep noop D5c
ochk "R8 remaining, a run interrupted by rows that are no anchor" "awaiting:chief:resume:$(iso_at 90000)"
ocell; r5; orow 3600 hold moved - "$HOLDROW"; TS_OWNER_HELD=yes
ochk "R9 remaining, a labelled hold newer than the park" "awaiting:operator:hold:$(iso_at 3600)"
ocell; r5; orow 3600 hold moved - "$HOLDROW"
ochk "R10 the same hold without the label" "awaiting:chief:resume:$(iso_at 7200)"
ocell; r5; orow 3600 hold miss - "$HOLDROW"; TS_OWNER_HELD=yes
ochk "R11 a hold that missed" "awaiting:chief:resume:$(iso_at 7200)"
ocell; r5; orow 3600 hold moved - "$HOLDROW"; orow 1800 hold-release moved -; TS_OWNER_HELD=yes
ochk "R12 a hold, then a release" "awaiting:chief:resume:$(iso_at 7200)"
ocell; r5; orow 3600 hold moved - '{"owner":"Bad Who","reason":"r"}'; TS_OWNER_HELD=yes
ochk "R13 a hold whose owner fails the pattern" "awaiting:chief:resume:$(iso_at 7200)"

ocell; d6n; orow 90000 wrapped noop D6n
orow 7200 merge pending - '{"pr":"11","head":"0000000000000000000000000000000000000011","contract":"no","stage":"pre-merge"}'; orow 60 sweep noop D6n
ochk "X1 a pre-merge row whose PR is open is no anchor" "awaiting:chief:d6n:$(iso_at 90000)"
ocell; owrap -; orow 3600 sweep miss - '{"stage":"merged-no-row","merged_pr":"5"}'
ochk "X2 no merge row, a merged PR (D5c merged-no-row)" none
check "ts_owner X2: the derive says merged-no-row" "$TS_STAGE/$TS_RULE" "merged-no-row/D5c"

ts_oans_rows() {
    if [ "$1" = - ]; then unset TS_OWNER_ROWS; else export TS_OWNER_ROWS=$1; fi
    ts_owner "$OK"
    unset TS_OWNER_ROWS
}
ocell; d6n; orow 7200 wrapped noop D6n; orow 3600 hold moved - "$HOLDROW"; TS_OWNER_HELD=yes; ts_derive "$OK"
ts_merge_rows "$olog" | ts_owner_rows > "$tmp/orows"
check "ts_owner rows file, hold cell: the same answer as the log" "$(ts_oans_rows "$tmp/orows")" "$(ts_oans_rows -)"
ocell; owrap -; omerge 7200 no "$OWEDROW"; ts_derive "$OK"
ts_merge_rows "$olog" | ts_owner_rows > "$tmp/orows"
check "ts_owner rows file, owed cell: the same answer as the log" "$(ts_oans_rows "$tmp/orows")" "$(ts_oans_rows -)"
ocell; r5; ts_derive "$OK"
ts_merge_rows "$olog" | ts_owner_rows > "$tmp/orows"
check "ts_owner rows file, park cell: the same answer as the log" "$(ts_oans_rows "$tmp/orows")" "$(ts_oans_rows -)"
check "ts_owner rows file, park cell: and it is the park's answer" "$(ts_oans_rows "$tmp/orows" | cut -f1,2,5)" "$(printf 'awaiting\tchief\tresume')"

ocell; owrap -; omerge 100000 no '{"remainder":"remaining"}'; orow 25200 wrapped noop D5c; orow 60 sweep noop D5c
ts_derive "$OK"
check "ts_owner resume: since is the first D5c row, due 6 h later, already past" "$(ts_owner "$OK" | cut -f3,4)" "$(printf '%s\t%s' "$(iso_at 25200)" "$(iso_at 3600)")"

plog="$tmp/park.jsonl"
: > "$plog"
pk() {
    jq -nc --arg ts "$(iso_at "$2")" --arg k "$1" --arg e "$3" --arg r "$4" --arg rule "$5" --argjson x "${6:-$empty}" \
        '{ts: $ts, event: $e, key: $k, result: $r} + (if $rule == "-" then {} else {rule: $rule} end) + $x' >> "$plog" || { echo "FAIL - fixture: pk jq failed ($*)"; exit 1; }
}
pk ACME-9401 90000 wrapped noop D6n; pk ACME-9401 7200 live skip RM; pk ACME-9401 7200 live disabled -; pk ACME-9401 7200 sweep deferred - '{"stage":"lock"}'; pk ACME-9401 7200 sweep noop D5; pk ACME-9401 60 sweep noop D6n
pk ACME-9402 108000 wrapped noop D6n; pk ACME-9402 7200 live noop D5; pk ACME-9402 3600 wrapped noop D6n; pk ACME-9402 60 sweep noop D6n
pk ACME-9403 7200 wrapped noop D6n; pk ACME-9403 3600 live deferred D5; pk ACME-9403 60 sweep noop D6n
pk ACME-9404 7200 wrapped noop D6n; pk ACME-9404 3600 pr-open moved D5
pk ACME-9405 90000 wrapped noop D6n; pk ACME-9405 7200 hold moved D6n; pk ACME-9405 60 sweep noop D6n
pk ACME-9406 3600 wrapped moved D6n
pk ACME-9407 90000 wrapped noop D6n; pk ACME-9407 7200 merge pending - '{"pr":"11","head":"0000000000000000000000000000000000000011","contract":"no","stage":"pre-merge"}'; pk ACME-9407 60 sweep noop D6n
pk ACME-9408 7200 wrapped noop D6n; pk ACME-9408 60 sweep noop D6n
pk ACME-9409 7200 wrapped noop D6n; pk ACME-9409 3600 wrapped noop D5c
parks=$(ts_park_since_rows "$plog")
prow() { printf '%s' "$parks" | awk -F'\t' -v k="ACME-$1" '$1 == k { printf "%s%s=%s", (n++ ? "," : ""), $2, $3 }'; }
check "park rows: rows that are no anchor inside the run do not restart it" "$(prow 9401)" "D6n=$(iso_at 90000)"
check "park rows: an event=live row is an anchor" "$(prow 9402)" "D6n=$(iso_at 3600)"
check "park rows: an event=live result=deferred row is one too" "$(prow 9403)" "D6n=$(iso_at 60)"
check "park rows: a moved row of another rule after the last rule row leaves no start" "$(prow 9404)" ""
check "park rows: a hold row inside the run starts nothing" "$(prow 9405)" "D6n=$(iso_at 90000)"
check "park rows: a moved anchor that carries the rule is the start" "$(prow 9406)" "D6n=$(iso_at 3600)"
check "park rows: a dropped pre-merge row is no anchor" "$(prow 9407)" "D6n=$(iso_at 90000)"
check "park rows: no anchor at all, the first rule row is the start" "$(prow 9408)" "D6n=$(iso_at 7200)"
check "park rows: one row per rule of a key" "$(prow 9409)" "D6n=$(iso_at 7200),D5c=$(iso_at 3600)"

check "ts_now: prints TICKET_STATUS_NOW when it is digits" "$(ts_now)" "$NOW"
tnow=$(TICKET_STATUS_NOW=abc ts_now); tdiff=$((tnow - $(date -u +%s))); check "ts_now: abc reads the wall clock (within 5 s)" "$([ "${tdiff#-}" -le 5 ] && echo ok)" ok
tnow=$(unset TICKET_STATUS_NOW; ts_now); tdiff=$((tnow - $(date -u +%s))); check "ts_now: unset reads the wall clock (within 5 s)" "$([ "${tdiff#-}" -le 5 ] && echo ok)" ok

bsdpath=$PATH
if date -u -d 2026-01-01 +%s >/dev/null 2>&1; then # gnu-ok: the probe itself, the shim below needs a GNU date
    mkdir -p "$tmp/bsd"
    cat >"$tmp/bsd/date" <<'EOS'
#!/usr/bin/env bash
real=$BSD_SHIM_REAL_DATE
orig=("$@")
j=0 r="" v="" out="" fmt="" str=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -d) echo "date: illegal option -- d" >&2; exit 1 ;;
        -j) j=1; shift ;;
        -f) fmt=${2:-}; str=${3:-}; shift 3 ;;
        -r) r=${2:-}; shift 2 ;;
        -v*) v=${1#-v-}; v=${v%d}; shift ;;
        +*) out=$1; shift ;;
        *) shift ;;
    esac
done
if [ "$j" = 1 ]; then
    case "$fmt" in
        %Y-%m-%d)
            base=$("$real" -u -d "${str:0:7}-01" +%s) || exit 1
            e=$((base + (10#${str:8:2} - 1) * 86400)) ;;
        %Y-%m-%dT%H:%M:%SZ)
            base=$("$real" -u -d "${str:0:7}-01" +%s) || exit 1
            e=$((base + (10#${str:8:2} - 1) * 86400 + 10#${str:11:2} * 3600 + 10#${str:14:2} * 60 + 10#${str:17:2})) ;;
        *) e=$("$real" -u -d "$str" +%s) || exit 1 ;;
    esac
    exec "$real" -u -d "@$e" "$out"
fi
[ -z "$r" ] || exec "$real" -u -d "@$r" "$out"
[ -z "$v" ] || exec "$real" -u -d "$v days ago" "$out"
exec "$real" "${orig[@]}"
EOS
    chmod +x "$tmp/bsd/date"
    BSD_SHIM_REAL_DATE=$(command -v date)
    export BSD_SHIM_REAL_DATE
    bsdpath="$tmp/bsd:$PATH"
fi
S0=2026-11-01T00:00:00Z
check "ts_await_due: chief 24 h" "$(ts_await_due $S0 chief)" 2026-11-02T00:00:00Z
check "ts_await_due: operator 72 h" "$(ts_await_due $S0 operator)" 2026-11-04T00:00:00Z
check "ts_await_due: any other owner 72 h" "$(ts_await_due $S0 legal)" 2026-11-04T00:00:00Z
check "ts_await_due: resume 6 h" "$(ts_await_due $S0 resume)" 2026-11-01T06:00:00Z
check "ts_await_due: a by date wins as 23:59:59Z" "$(ts_await_due $S0 chief 2026-11-05)" 2026-11-05T23:59:59Z
check "ts_await_due: a date 30 days out is clamped to 14 d" "$(ts_await_due $S0 chief 2026-12-01)" 2026-11-15T00:00:00Z
check "ts_await_due: TTL_CHIEF overrides its row" "$(TICKET_STATUS_AWAIT_TTL_CHIEF=2h ts_await_due $S0 chief)" 2026-11-01T02:00:00Z
check "ts_await_due: TTL_OPERATOR overrides its row" "$(TICKET_STATUS_AWAIT_TTL_OPERATOR=5d ts_await_due $S0 operator)" 2026-11-06T00:00:00Z
check "ts_await_due: TTL_OTHER overrides its row" "$(TICKET_STATUS_AWAIT_TTL_OTHER=1h ts_await_due $S0 legal)" 2026-11-01T01:00:00Z
check "ts_await_due: TTL_RESUME overrides its row" "$(TICKET_STATUS_AWAIT_TTL_RESUME=10h ts_await_due $S0 resume)" 2026-11-01T10:00:00Z
check "ts_await_due: MAX caps a TTL" "$(TICKET_STATUS_AWAIT_MAX=1d ts_await_due $S0 operator)" 2026-11-02T00:00:00Z
for bad in abc 0h 5m; do
    check "ts_await_due: TTL_CHIEF=$bad reads as the default" "$(TICKET_STATUS_AWAIT_TTL_CHIEF=$bad ts_await_due $S0 chief)" 2026-11-02T00:00:00Z
    check "ts_await_env_bad: names TTL_CHIEF=$bad" "$(TICKET_STATUS_AWAIT_TTL_CHIEF=$bad ts_await_env_bad)" TICKET_STATUS_AWAIT_TTL_CHIEF
done
check "ts_await_due: MAX=30d reads as the 14 d default" "$(TICKET_STATUS_AWAIT_MAX=30d ts_await_due $S0 chief 2026-12-01)" 2026-11-15T00:00:00Z
check "ts_await_env_bad: names MAX=30d" "$(TICKET_STATUS_AWAIT_MAX=30d ts_await_env_bad)" TICKET_STATUS_AWAIT_MAX
check "ts_await_env_bad: names each bad variable, TTL_RESUME included, and no value" "$(TICKET_STATUS_AWAIT_TTL_OPERATOR=x TICKET_STATUS_AWAIT_TTL_OTHER=y TICKET_STATUS_AWAIT_TTL_RESUME=z ts_await_env_bad | sort | paste -sd, -)" "TICKET_STATUS_AWAIT_TTL_OPERATOR,TICKET_STATUS_AWAIT_TTL_OTHER,TICKET_STATUS_AWAIT_TTL_RESUME"
check "ts_await_env_bad: a clean env names nothing" "$(ts_await_env_bad)" ""
check "ts_await_due: TZ=Asia/Tokyo in the caller's env gives the same answer" "$(TZ=Asia/Tokyo ts_await_due $S0 chief 2026-11-05)" 2026-11-05T23:59:59Z
check "ts_await_due: and the same for a TTL" "$(TZ=Asia/Tokyo ts_await_due $S0 chief)" 2026-11-02T00:00:00Z
check "ts_await_due: 2026-02-30 is refused, no due" "$(ts_await_due $S0 chief 2026-02-30)" ""
ts_await_due $S0 chief 2026-02-30 >/dev/null; check "ts_await_due: 2026-02-30 is refused with rc 1" "$?" 1
check "ts_await_due under the BSD date: the chief row is as with the system date (control)" "$(PATH="$bsdpath" ts_await_due $S0 chief)" 2026-11-02T00:00:00Z
check "ts_await_due under the BSD date: the by row is as with the system date (control)" "$(PATH="$bsdpath" ts_await_due $S0 chief 2026-11-05)" 2026-11-05T23:59:59Z
check "ts_await_due under the BSD date: 2026-02-30 is refused, not rolled to 2026-03-02" "$(PATH="$bsdpath" ts_await_due $S0 chief 2026-02-30)" ""
PATH="$bsdpath" ts_await_due $S0 chief 2026-02-30 >/dev/null; check "ts_await_due under the BSD date: 2026-02-30 is refused with rc 1" "$?" 1
_ts_date_ok 2026-11-05; check "_ts_date_ok: a real date passes" "$?" 0
_ts_date_ok 2026-02-30; check "_ts_date_ok: a day that does not exist fails" "$?" 1
_ts_date_ok tomorrow; check "_ts_date_ok: a word fails" "$?" 1
PATH="$bsdpath" _ts_date_ok 2026-02-30; check "_ts_date_ok under the BSD date: 2026-02-30 fails" "$?" 1
PATH="$bsdpath" _ts_date_ok 2026-11-05; check "_ts_date_ok under the BSD date: a real date passes (control)" "$?" 0

unset TICKET_STATUS_NOW
export TICKET_STATUS_QUEUE_LOCK="$tmp/lock.sh"
unset TS_SNAPSHOT_DIR TS_EVENT TS_OWNER_HELD TS_OWNER_ROWS
export TICKET_STATUS_STATE_DIR="$tmp/qstate"
mkdir -p "$TICKET_STATUS_STATE_DIR/workers" "$tmp/qbin" "$tmp/qroot" "$tmp/qnoroot"
printf 'himmel_github_token_vm2=ghp_TSREAD0123456789\n' > "$tmp/qroot/.env"
: > "$tmp/qnoroot/.env"
cat > "$tmp/qjira" <<'EOF'
#!/usr/bin/env bash
printf '{"fields":{"status":{"name":"In Progress"},"issuetype":{"name":"Task"}}}\n'
EOF
cat > "$tmp/qbin/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "api -i user" ]; then printf '\n{"id":%s}\n' "$([ -n "${GH_TOKEN:-}" ] && echo 2 || echo 1)"; exit 0; fi
printf '%s\n' "$*" >> "$QGH_LOG"
printf '%s %s %s\n' "${GH_TOKEN:-main}" "$1" "$2" >> "$QGH_LOG.tok"
if [ -n "${GH_TOKEN:-}" ] && [ -n "${QGH_READ_RL:-}" ]; then echo 'GraphQL: API rate limit already exceeded for user ID 2.' >&2; exit 1; fi
if [ -n "${QGH_ONE_PR:-}" ] && [ "$1 $2" = "pr list" ]; then
    case "$*" in *"--state open"*) echo '[{"number":7,"title":"fix: [ACME-9201] x","headRefOid":"h7","baseRefName":"main","reviewDecision":""}]'; exit 0 ;; esac
fi
[ "$1 $2" != "pr list" ] || echo '[]'
EOF
chmod +x "$tmp/qjira" "$tmp/qbin/gh"
printf -- '- 10:00 LIVE — started\n' > "$tmp/qowner.md"
jq -nc --arg doc "$tmp/qowner.md" '{doc:$doc,docs:[$doc],prs:{}}' > "$TICKET_STATUS_STATE_DIR/workers/ACME-9201.json"
qplant() {
    local now; now=$(date +%s)
    mkdir -p "$1"
    printf 'main\tgraphql\t%s\t5000\t%s\t%s\t%s\nmain\tcore\t4000\t5000\t%s\t%s\tok\n' "$2" "$((now + 1800))" "$now" "$3" "$((now + 1800))" "$now" > "$1/quota.tsv"
}
printf '. %q\n' "$HERE/ticket-status.sh" > "$tmp/qderive.sh"
cat >> "$tmp/qderive.sh" <<'EOF'
ts_derive ACME-9201
printf '%s/%s/%s/%s' "$TS_DERIVED" "$TS_RESULT" "$TS_STAGE" "$TS_RULE"
EOF
qderive() {
    local q=()
    : > "$tmp/qgh.log"; : > "$tmp/qgh.log.tok"
    [ "$1" = - ] || q=("HIMMEL_QUOTA_DIR=$1")
    env -u HIMMEL_QUOTA_DIR -u himmel_github_token_vm2 ${q[@]+"${q[@]}"} GH_READ_ENV_ROOT="${QROOT:-$tmp/qnoroot}" \
        PATH="$tmp/qbin:$PATH" QGH_LOG="$tmp/qgh.log" WORKER_SESSION_JIRA_CLI="$tmp/qjira" \
        bash "$tmp/qderive.sh" 2> "$tmp/qerr"
}
qplant "$tmp/q-out" 0 refused
check "9479 T8: a paused live derive is no-write + miss stage=gh" "$(qderive "$tmp/q-out")" "no-write/miss/gh/"
check "9479 T8: the pause line is on stderr" "$(grep -c '^QUOTA-PAUSE github graphql token=main remaining=0 .* caller=ticket-status nothing-was-judged$' "$tmp/qerr")" 1
check "9479 T8: a paused live derive makes no gh call" "$(wc -l < "$tmp/qgh.log" | tr -d ' ')" 0
qplant "$TICKET_STATUS_STATE_DIR/quota" 0 refused
check "9479 T8: with no HIMMEL_QUOTA_DIR the readings are the state dir's" "$(qderive -)" "no-write/miss/gh/"
check "9479 T8: and still no gh call" "$(wc -l < "$tmp/qgh.log" | tr -d ' ')" 0
qplant "$tmp/q-ok" 4000 ok
check "9479 T8 RED control: a healthy budget derives" "$(qderive "$tmp/q-ok")" "In Progress///D5"
check "9479 T8 RED control: no pause line" "$(grep -c 'QUOTA-PAUSE\|GH-STALL' "$tmp/qerr")" 0
check "9479 T8 RED control: the healthy derive reads the PR list" "$(grep -c '^pr list' "$tmp/qgh.log")" 1
qplant "$tmp/q-hung" 4000 timed-out
check "9479 T8: a timed-out probe is a pause too" "$(qderive "$tmp/q-hung")" "no-write/miss/gh/"
check "9479 T8: named GH-STALL on stderr" "$(grep -c '^GH-STALL github read timed out' "$tmp/qerr")" 1

qplant_read() {
    qplant "$1" 4000 ok
    local now; now=$(date +%s)
    printf 'read\tgraphql\t%s\t5000\t%s\t%s\t%s\nread\tcore\t4000\t5000\t%s\t%s\tok\n' "$2" "$((now + 1800))" "$now" "$3" "$((now + 1800))" "$now" >> "$1/quota.tsv"
}
qplant_read "$tmp/q-rok" 4000 ok
check "9479 T11: a healthy derive with a read token derives" "$(QROOT="$tmp/qroot" qderive "$tmp/q-rok")" "In Progress///D5"
check "9479 T11: its PR list goes out on the read token" "$(grep -c '^ghp_TSREAD0123456789 pr list$' "$tmp/qgh.log.tok")" 1
check "9479 T11: and no read rides main" "$(grep -c '^main ' "$tmp/qgh.log.tok")" 0
check "9479 T11: a read token rate-limited after an ok probe leaves the derive unread (a scan)" "$(QGH_READ_RL=1 QROOT="$tmp/qroot" qderive "$tmp/q-rok")" "no-write/miss/gh/"
check "9479 T11: and the refused read is not retried on main" "$(grep -c '^main ' "$tmp/qgh.log.tok")" 0
mkdir -p "$tmp/q-rcore"
qnow=$(date +%s)
printf 'main\tgraphql\t4000\t5000\t%s\t%s\tok\nmain\tcore\t100\t5000\t%s\t%s\tok\nread\tgraphql\t4000\t5000\t%s\t%s\tok\nread\tcore\t4000\t5000\t%s\t%s\tok\n' \
    "$((qnow + 1800))" "$qnow" "$((qnow + 1800))" "$qnow" "$((qnow + 1800))" "$qnow" "$((qnow + 1800))" "$qnow" > "$tmp/q-rcore/quota.tsv"
check "9479 T11: an open PR's classic protection read (main's) pauses on main core under the floor" "$(QGH_ONE_PR=1 QROOT="$tmp/qroot" qderive "$tmp/q-rcore" | cut -d/ -f1-2)" "no-write/miss"
check "9479 T11: that pause line names main core" "$(grep -c '^QUOTA-PAUSE github core token=main remaining=100 .* caller=ticket-status nothing-was-judged$' "$tmp/qerr")" 1
check "9479 T11: and no read spends main" "$(grep -c '^main ' "$tmp/qgh.log.tok")" 0
qplant_read "$tmp/q-rout" 0 refused
check "9479 T11: the scan gate pauses on the read token's row" "$(QROOT="$tmp/qroot" qderive "$tmp/q-rout")" "no-write/miss/gh/"
check "9479 T11: the pause line names the read token" "$(grep -c '^QUOTA-PAUSE github graphql token=read remaining=0 .* caller=ticket-status nothing-was-judged$' "$tmp/qerr")" 1
check "9479 T11: a paused derive makes no gh call" "$(wc -l < "$tmp/qgh.log" | tr -d ' ')" 0
qplant "$tmp/q-r401" 0 refused
printf 'read\tgraphql\t-\t-\t-\t%s\tunreadable\nread\tcore\t-\t-\t-\t%s\tunreadable\n' "$(date +%s)" "$(date +%s)" >> "$tmp/q-r401/quota.tsv"
check "9479 T11: a read token that probes unreadable (a 401) gates on main's row, and main at 0 pauses the derive" "$(QROOT="$tmp/qroot" qderive "$tmp/q-r401")" "no-write/miss/gh/"
check "9479 T11: that pause line names main" "$(grep -c '^QUOTA-PAUSE github graphql token=main remaining=0 .* caller=ticket-status nothing-was-judged$' "$tmp/qerr")" 1
check "9479 T11: and no read went out" "$(wc -l < "$tmp/qgh.log" | tr -d ' ')" 0
check "9479 T11 RED control: with no read token configured the derive reads on main, as today" "$(qderive "$tmp/q-rok")" "In Progress///D5"
check "9479 T11 RED control: the PR list goes out on main" "$(grep -c '^main pr list$' "$tmp/qgh.log.tok")" 1

export HIMMEL_QUOTA_DIR="$tmp/quota-mr"
mkdir -p "$tmp/mrbin"
cat > "$tmp/mrbin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s %s %s %s\n' "${GH_TOKEN:-main}" "$1" "$2" "$3" >> "$MR_TOK_LOG"
[ -z "${MR_HANG:-}" ] || exec -a "mr-sleep-$MR_HANG" sleep 30
if [ -n "${GH_TOKEN:-}" ] && [ -n "${MR_READ_RL:-}" ]; then echo 'GraphQL: API rate limit already exceeded for user ID 2.' >&2; exit 1; fi
[ "$1 $2" != "pr view" ] || echo "MERGED 0000000000000000000000000000000000000012"
EOF
chmod +x "$tmp/mrbin/gh"
mr_t11() {
    local root="$1"
    shift
    : > "$tmp/mrtok.log"
    env -u MERGE_ROWS_GH -u himmel_github_token_vm2 PATH="$tmp/mrbin:$PATH" GH_READ_ENV_ROOT="$root" MR_TOK_LOG="$tmp/mrtok.log" "$@" \
        python3 -I "$HERE/merge-rows-effective.py" "$tmp/mr12.jsonl" 2>/dev/null | grep -c '"pr":"12"'
}
printf '{"ts":"t","event":"merge","key":"ACME-9102","pr":"12","head":"0000000000000000000000000000000000000012","contract":"yes","result":"pending","stage":"pre-merge"}\n' > "$tmp/mr12.jsonl"
check "9479 T11: merge-rows keeps a merged PR's pre-merge row read through the router" "$(mr_t11 "$tmp/qroot")" 1
check "9479 T11: merge-rows' PR read goes out on the read token" "$(grep -c '^ghp_TSREAD0123456789 pr view 12$' "$tmp/mrtok.log")" 1
check "9479 T11 RED control: with no read token configured merge-rows reads on main" "$(mr_t11 "$tmp/qnoroot")" 1
check "9479 T11 RED control: its PR read goes out on main, as today" "$(grep -c '^main pr view 12$' "$tmp/mrtok.log")" 1
mrtag="mrhang$$"
check "9479 T11: a hung read under a 3 s budget is not counted" "$(mr_t11 "$tmp/qroot" MR_HANG="$mrtag" MERGE_ROWS_BUDGET_SECS=3)" 0
sleep 1
check "9479 T11: and the router's own bound left no gh behind" "$(pgrep -f "mr-sleep-$mrtag" | grep -c .)" 0
pkill -f "mr-sleep-$mrtag" 2>/dev/null
check "9479 T11: under 2 s of budget no read starts (the router's bound could not end first)" "$(mr_t11 "$tmp/qroot" MERGE_ROWS_BUDGET_SECS=1.5)" 0
check "9479 T11: and nothing went out" "$(grep -c . "$tmp/mrtok.log")" 0
printf '. %q\n' "$HERE/ticket-status.sh" > "$tmp/mrts.sh"
cat >> "$tmp/mrts.sh" <<'EOF'
ts_merge_rows "$1"
EOF
: > "$tmp/mrtok.log"
check "9479 T11: ticket-status's merge-rows read, rate-limited on the read token, counts no row (a scan)" \
    "$(env -u MERGE_ROWS_GH -u himmel_github_token_vm2 PATH="$tmp/mrbin:$PATH" GH_READ_ENV_ROOT="$tmp/qroot" MR_TOK_LOG="$tmp/mrtok.log" MR_READ_RL=1 \
        bash "$tmp/mrts.sh" "$tmp/mr12.jsonl" 2>/dev/null | grep -c '"pr":"12"')" 0
check "9479 T11: and is not retried on main" "$(grep -c '^main ' "$tmp/mrtok.log")" 0

mrow() { printf '{"event":"merge","key":"ACME-1","pr":"%s","head":"%s","n":%s,%s}\n' "$1" "$2" "$3" "$4"; }
pre='"result":"pending","stage":"pre-merge"' no='"result":"not-merged"' yes='"contract":"yes","result":"moved"'
{
    mrow 1 a 1 "$pre"; mrow 2 a 2 "$pre"; mrow 1 a 3 "$no"; mrow 1 a 4 "$pre"; mrow 2 a 5 "$yes"
    mrow 1 a 6 '"result":"moved"'; mrow 1 a 7 "$pre"; mrow 1 b 8 "$yes"
    mrow 3 a 9 "$pre"; mrow 3 a 10 "$no"; mrow 3 a 11 "$yes"
    mrow 4 a 12 "$pre"; mrow 4 a 13 "$yes"; mrow 4 a 14 "$no"
} > "$tmp/mrnear.jsonl"
check "13888: each pre-merge row is settled by the nearest later row of its own ticket, PR and head" \
    "$(MERGE_ROWS_GH=false python3 -I "$HERE/merge-rows-effective.py" "$tmp/mrnear.jsonl" 2>/dev/null | grep -o '"n":[0-9]*' | cut -d: -f2 | paste -sd' ')" \
    "2 3 5 6 8 10 11 12 13 14"

{ mrow 5 a 15 "$pre"; mrow 5 a 16 '"result":"moved"'; mrow 6 a 17 "$pre"; } > "$tmp/mrunread.jsonl"
got=$(MERGE_ROWS_GH=false python3 -I "$HERE/merge-rows-effective.py" "$tmp/mrunread.jsonl" 2>"$tmp/mrunread.err")
check "14337: an unreadable PR exits 0, keeps the other rows and warns with its key" \
    "$? $(grep -o '"n":[0-9]*' <<<"$got" | cut -d: -f2 | paste -sd' ') $(grep -c 'warn: PR 6 unreadable.* key=ACME-1$' "$tmp/mrunread.err")" \
    "0 16 1"

u8lib="$tmp/u8lib"; mkdir -p "$u8lib"
printf 'import sys\nsys.exit(1)\n' > "$u8lib/fleet_runtime.py"
printf -- '- 10:00 WRAPPED — ended\n' > "$tmp/u8-wrapped.md"
printf -- '- 10:00 LIVE — working\n' > "$tmp/u8-working.md"
: > "$tmp/u8-empty.md"
ucall() { _TS_LIB_DIR="$u8lib" TICKET_STATUS_QUEUE_LOCK="${U8_LOCK:-$tmp/lock-free.sh}" ts_worker_state "$@"; }
check "U8: with no second argument the disposition is read the one-doc way (here a fault, so unknown)" "$(ucall "$tmp/u8-wrapped.md")" unknown
check "U8: a supplied legacy disposition replaces that read, and the newest marker decides" "$(ucall "$tmp/u8-wrapped.md" '"legacy"')" wrapped
check "U8: a supplied legacy disposition, no marker and a free lock is unknown, not free" "$(ucall "$tmp/u8-empty.md" '"legacy"')" unknown
for word in pending committed unknown; do
    check "U8: a supplied $word disposition reads unknown over an end marker" "$(ucall "$tmp/u8-wrapped.md" "\"$word\"")" unknown
done
check "U8: a supplied launched disposition leaves the markers and the lock to decide" "$(ucall "$tmp/u8-wrapped.md" '"launched"')" wrapped
check "U8: a supplied refused disposition, no marker and a free lock reads wrapped" "$(ucall "$tmp/u8-empty.md" '"refused"')" wrapped
check "U8: a supplied complete disposition, no marker and a free lock reads wrapped" "$(ucall "$tmp/u8-empty.md" '"complete"')" wrapped
check "U8: a supplied refused disposition does not hide a held lock" "$(U8_LOCK="$tmp/lock.sh" ucall "$tmp/u8-working.md" '"refused"')" live
check "U8: a supplied refused disposition does not hide a live-class marker over a free lock" "$(ucall "$tmp/u8-working.md" '"refused"')" unknown
for junk in '"bogus"' 'legacy' '' '"legacy" '; do
    check "U8: a second argument that is not a recognised word ($junk) is not used" "$(ucall "$tmp/u8-wrapped.md" "$junk")" unknown
done

printf -- '- 10:00 LIVE — working\n' > "$tmp/u8-unread.md"
for word in refused complete; do
    check "X07-6 control: a readable doc with a LIVE marker, a $word receipt and a free lock reads unknown" "$(ucall "$tmp/u8-unread.md" "\"$word\"")" unknown
done
chmod 000 "$tmp/u8-unread.md"
if [ -r "$tmp/u8-unread.md" ]; then
    echo "SKIP - X07-6 an unreadable doc with a refused receipt and a free lock reads unknown, not wrapped: this user reads a mode 000 file"
else
    for word in refused complete; do
        check "X07-6 an unreadable doc with a $word receipt and a free lock reads unknown, not wrapped" "$(ucall "$tmp/u8-unread.md" "\"$word\"")" unknown
    done
fi
chmod 644 "$tmp/u8-unread.md"
for word in refused complete; do
    check "X07-6 a missing doc with a $word receipt and a free lock reads wrapped" "$(ucall "$tmp/u8-missing.md" "\"$word\"")" wrapped
done
ts_marker_newest "$tmp/u8-empty.md" >/dev/null; check "X07-6 ts_marker_newest control: a readable doc with no marker is rc 0" "$?" 0
mkdir -p "$tmp/gbin" "$tmp/u8-dir.md"
ts_marker_newest "$tmp/u8-dir.md" >/dev/null; check "X07-6 ts_marker_newest: a doc it cannot read is rc 1" "$?" 1
ts_marker_newest "$tmp/u8-missing.md" >/dev/null; check "X07-6 ts_marker_newest: a missing doc is rc 2" "$?" 2
(cd "$tmp" && ts_marker_newest u8-no-such-here.md >/dev/null); check "X07-6 ts_marker_newest: a missing doc named without a slash is rc 2" "$?" 2
cat > "$tmp/gbin/grep" <<'EOF'
#!/bin/sh
[ "${GREP_STANDIN_RC:-1}" -ne 2 ] || echo "grep: (standard input): Input/output error" >&2
exit "${GREP_STANDIN_RC:-1}"
EOF
chmod +x "$tmp/gbin/grep"
check "X07-6 a doc that is a directory, with a refused receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-dir.md" '"refused"')" unknown
check "X07-6 a directory that grep reads as empty, with a refused receipt and a free lock, reads unknown, not wrapped" "$(PATH="$tmp/gbin:$PATH" GREP_STANDIN_RC=1 ucall "$tmp/u8-dir.md" '"refused"')" unknown
check "X07-6 a doc that opens but fails when read, with a refused receipt and a free lock, reads unknown, not wrapped" "$(PATH="$tmp/gbin:$PATH" GREP_STANDIN_RC=2 ucall "$tmp/u8-empty.md" '"refused"')" unknown
check "X07-6 control: a readable doc that grep finds no marker in (exit 1), with a refused receipt and a free lock, reads wrapped" "$(PATH="$tmp/gbin:$PATH" GREP_STANDIN_RC=1 ucall "$tmp/u8-empty.md" '"refused"')" wrapped
mkfifo "$tmp/u8-fifo.md"
python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$tmp/u8-sock.md"
printf -- '- 10:00 LIVE — working\n\000\n' > "$tmp/u8-nul-live.md"
printf -- '- a note\n\000\n' > "$tmp/u8-nul-plain.md"
printf -- '- 10:00 LIVE — work\377ing\n' > "$tmp/u8-badutf.md"
ln -s "$tmp/u8-wrapped.md" "$tmp/u8-link.md"
fifo_state() {
    local fid pid i=0 hung=""
    ( while :; do : > "$tmp/u8-fifo.md"; done ) &
    fid=$!
    ( ucall "$tmp/u8-fifo.md" '"refused"' > "$tmp/fifo.out" 2>/dev/null ) &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        [ "$i" -lt 30 ] || { hung=yes; break; }
        sleep 0.1 2>/dev/null || sleep 1
        i=$((i + 1))
    done
    kill "$fid" 2>/dev/null
    wait "$fid" 2>/dev/null
    [ -z "$hung" ] || kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    if [ -n "$hung" ]; then echo HUNG; else cat "$tmp/fifo.out"; fi
}
check "X07-6 a doc with a NUL byte and a LIVE marker, with a refused receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-nul-live.md" '"refused"')" unknown
check "X07-6 a doc with a NUL byte and no marker, with a refused receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-nul-plain.md" '"refused"')" unknown
check "X07-6 a doc with a byte that is not valid UTF-8 and a LIVE marker is read as text and reads unknown, not wrapped" "$(export LC_ALL=C.UTF-8; ucall "$tmp/u8-badutf.md" '"refused"')" unknown
check "X07-6 a UNIX socket as the doc, with a refused receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-sock.md" '"refused"')" unknown
check "X07-6 a FIFO as the doc, with a refused receipt and a free lock, returns and reads unknown, not wrapped" "$(fifo_state)" unknown
check "X07-6 control: a symlink to a readable doc with an end marker is read as that doc" "$(ucall "$tmp/u8-link.md" '"refused"')" wrapped
ln -s "$tmp/u8-no-target.md" "$tmp/u8-dangling.md"
for word in refused complete; do
    check "X07-6 a dangling symlink as the doc, with a $word receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-dangling.md" "\"$word\"")" unknown
done
mkdir -p "$tmp/u8-locked"
chmod 000 "$tmp/u8-locked"
if [ -x "$tmp/u8-locked" ]; then
    echo "SKIP - X07-6 a missing doc inside a directory that cannot be searched reads unknown, not wrapped: this user searches a mode 000 directory"
else
    for word in refused complete; do
        check "X07-6 a missing doc inside a directory that cannot be searched, with a $word receipt and a free lock, reads unknown, not wrapped" "$(ucall "$tmp/u8-locked/gone.md" "\"$word\"")" unknown
    done
    ts_marker_newest "$tmp/u8-locked/gone.md" >/dev/null; check "X07-6 ts_marker_newest: a doc whose directory cannot be searched is rc 1" "$?" 1
fi
chmod 755 "$tmp/u8-locked"

reqcount() { grep -c . "$tmp/req-calls" 2>/dev/null || echo 0; }
ts_required_set() { echo "$1" >> "$tmp/req-calls"; [ -z "${REQ_FAIL:-}" ] || return 1; printf '%s\t\n' "${REQ_SET:-ci-quick}"; }
export TICKET_STATUS_STATE_DIR="$tmp/state-req"
export GH_REPO=own/alpha GH_HOST=github.com
fresh_snapshot() { rm -rf "$tmp/snap-req"; mkdir -p "$tmp/snap-req"; TS_SNAPSHOT_DIR="$tmp/snap-req"; }
: > "$tmp/req-calls"
fresh_snapshot; TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
fresh_snapshot; out=$(TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: a second snapshot inside the TTL reads the kept answer, not GitHub" "$(reqcount)" 1
check "required set: the kept answer is the one returned" "$out" "$(printf 'ci-quick\t')"
fresh_snapshot; TICKET_STATUS_REQSET_TTL=0 _ts_snap_required_set main >/dev/null
check "required set: TTL 0 reads GitHub again" "$(reqcount)" 2
: > "$tmp/req-calls"; rm -rf "$tmp/state-req"
fresh_snapshot; REQ_FAIL=1 TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
fresh_snapshot; TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
check "required set: an unreadable answer is never kept" "$(reqcount)" 2
printf '1\nstale\n' > "$tmp/state-req/required-set/github.com@own@alpha@main"
fresh_snapshot; out=$(TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: an entry older than the TTL is read again" "$out" "$(printf 'ci-quick\t')"
rm -rf "$tmp/state-req"
fresh_snapshot; GH_REPO=own/alpha REQ_SET=alpha-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
fresh_snapshot; out=$(GH_REPO=own/beta REQ_SET=beta-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: a second repository with the same base inside the TTL reads its own set" "$out" "$(printf 'beta-check\t')"
fresh_snapshot; out=$(GH_REPO=own/alpha REQ_SET=other TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: the first repository still reads its own kept set" "$out" "$(printf 'alpha-check\t')"
fresh_snapshot; GH_REPO=github.com/own/gamma REQ_SET=com-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
fresh_snapshot; out=$(GH_REPO=ghe.example.com/own/gamma REQ_SET=ghe-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: the same owner and repository on another host reads its own set" "$out" "$(printf 'ghe-check\t')"
fresh_snapshot; GH_REPO=ssh://git@host-a:2222/own/delta REQ_SET=a-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main >/dev/null
fresh_snapshot; out=$(GH_REPO=ssh://git@host-b:2222/own/delta REQ_SET=b-check TICKET_STATUS_REQSET_TTL=300 _ts_snap_required_set main)
check "required set: two hosts behind the same ssh port read their own sets" "$out" "$(printf 'b-check\t')"

out=$(ticket_keys_from_title 'feat(x): [ACME-11] and [OPS-7] together' 2>&1); rc=$?
check "title keys: a two-key title gives both keys, in title order" "$rc:$out" "0:$(printf 'ACME-11\nOPS-7')"
out=$(ticket_keys_from_title 'fix(y): [ACME-12] one thing' 2>&1); rc=$?
check "title keys: a one-key title gives one line" "$rc:$out" "0:ACME-12"
out=$(ticket_keys_from_title 'chore: no key here, ACME-13 unbracketed' 2>&1); rc=$?
check "title keys: a keyless title gives rc 1 and no output" "$rc:$out" "1:"

mkdir -p "$tmp/cntbin" "$tmp/batch"
cat > "$tmp/cntbin/python3" <<'EOF'
#!/usr/bin/env bash
case "$*" in *--doc=*) printf 'one-doc\n' ;; *) printf 'batch\n' ;; esac >> "$CNT_LOG"
exec "$SD_REAL_PYTHON" "$@"
EOF
chmod +x "$tmp/cntbin/python3"
batch_docs=""
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    printf -- '- 10:00 LIVE — started\n' > "$tmp/batch/ACME-$i-N1-leg.md"
    batch_docs="$batch_docs$tmp/batch/ACME-$i-N1-leg.md"$'\n'
done
printf -- '- 10:00 WRAPPED — done\n' > "$tmp/batch/ACME-13-N1-leg.md"
batch_docs="$batch_docs$tmp/batch/ACME-13-N1-leg.md"$'\n'
jq -nc --arg d "$tmp/batch/ACME-13-N1-leg.md" '{workers:[{doc:$d,attempt:{phase:"pending"}}]}' > "$tmp/batch/leg.fleet.json"
batch_states() {
    local d
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        ts_worker_state "$d"
    done <<<"$batch_docs"
}
export CNT_LOG="$tmp/cnt-plain.log"
: > "$CNT_LOG"
plain_states=$(PATH="$tmp/cntbin:$PATH" TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh" batch_states)
check "batch: without a preload every doc spawns its own disposition read" "$(grep -c 'one-doc' "$CNT_LOG")" 13
export CNT_LOG="$tmp/cnt-pre.log"
: > "$CNT_LOG"
pre_states=$(PATH="$tmp/cntbin:$PATH" TICKET_STATUS_QUEUE_LOCK="$tmp/lock-free.sh"; ts_preload_dispositions <<<"$batch_docs"; batch_states; rm -f "$TS_DISP_FILE")
check "batch: a preload reads every doc's disposition in one spawn" "$(grep -c . "$CNT_LOG")" 1
check "batch: the preloaded states equal the one-doc states" "$pre_states" "$plain_states"
check "batch: a pending attempt is still unknown after the preload" "$(printf '%s\n' "$pre_states" | tail -n 1)" unknown
unset CNT_LOG

live_doc="$tmp/live-doc.md"
if [ ! -d /proc/self ]; then
    _ts_no_live_session_on "$live_doc"; check "live sessions: without /proc a doc is never reported free" "$?" 1
else
stand_in_program "$(command -v sleep)" "$tmp/claude"
WORKER_SESSION_DOC="$live_doc" "$tmp/claude" 30 &
live_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ "$(cat "/proc/$live_pid/comm" 2>/dev/null)" = claude ] && break
    sleep 0.1
done
ts_preload_live_sessions
_ts_no_live_session_on "$live_doc"; check "live sessions: a doc a live claude names is not free" "$?" 1
_ts_no_live_session_on "$tmp/other-doc.md"; check "live sessions: a doc no claude names is free" "$?" 0
late_doc="$tmp/late-doc.md"
WORKER_SESSION_DOC="$late_doc" "$tmp/claude" 30 &
late_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ "$(cat "/proc/$late_pid/comm" 2>/dev/null)" = claude ] && break
    sleep 0.1
done
_ts_no_live_session_on "$late_doc"; check "live sessions: a session started after the preload is not free" "$?" 1
kill "$late_pid" 2>/dev/null; wait "$late_pid" 2>/dev/null
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
_ts_no_live_session_on "$live_doc"; check "live sessions: the preloaded answer is not scanned again" "$?" 1
unset TS_LIVE_DOCS TS_LIVE_DOCS_LOADED
_ts_no_live_session_on "$live_doc"; check "live sessions: control, with no preload a gone session is free" "$?" 0
fi

mkdir -p "$tmp/prbin"
export GHC_LOG="$tmp/gh-count.log"
: > "$GHC_LOG"
open_json='[{"number":7,"title":"fix: [ACME-1] a","headRefOid":"aaa","baseRefName":"main","reviewDecision":"APPROVED"},{"number":8,"title":"fix: [ACME-2] b","headRefOid":"bbb","baseRefName":"main","reviewDecision":""}]'
pr_reads() {
    local i
    unset TS_SNAPSHOT_DIR
    for i in 1 2 3 4 5 6 7 8 9 10; do ts_read_prs "ACME-$i"; printf '%s|' "$TS_HEADS"; done
}
_ts_gh() { printf '%s\n' "$*" >> "$GHC_LOG"; printf '%s\n' "$open_json"; }
plain_prs=$(pr_reads)
check "open PRs: without a batch every key spawns its own search list" "$(grep -cE '^pr list --state open --search ACME-[0-9]+ in:title --limit 50 --json number,title,headRefOid,baseRefName,reviewDecision$' "$GHC_LOG")" 10
check "open PRs: without a batch no other gh call is made" "$(grep -c . "$GHC_LOG")" 10
: > "$GHC_LOG"
TS_OPEN_PRS_JSON=$open_json
batch_prs=$(pr_reads)
unset TS_OPEN_PRS_JSON
check "open PRs: a batched list spawns no gh list per key" "$(grep -c . "$GHC_LOG")" 0
check "open PRs: the batched list names each key's own PRs" "$batch_prs" "7:aaa|8:bbb|||||||||"
check "open PRs: the per-key read returns the same rows as the batched list" "$plain_prs" "$batch_prs"
unset GHC_LOG

mkdir -p "$tmp/d5d-state"
printf '%s\n' '{"key":"ACME-5","rule":"D5d","merged_pr":"9","owner":"chief by 2026-12-01"}' '{"key":"ACME-6","rule":"D5d","merged_pr":"9","owner":"operator by 2026-12-02"}' '{"key":"ACME-5","rule":"D5d","merged_pr":"9","owner":"proof by 2026-12-03"}' > "$tmp/d5d-state/status-events.jsonl"
d5d_owners=$(TICKET_STATUS_STATE_DIR="$tmp/d5d-state"; ts_preload_d5d; rm -f "$tmp/d5d-state/status-events.jsonl"; _ts_d5d ACME-5 9; printf '%s|' "$TS_D5D_OWNER"; _ts_d5d ACME-6 9; printf '%s|' "$TS_D5D_OWNER"; rm -f "$TS_D5D_FILE")
check "D5d: one preloaded read answers each key's newest owner without the log" "$d5d_owners" "proof by 2026-12-03|operator by 2026-12-02|"

cat > "$tmp/lock-count.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\t%s\n' "$1" "$2" >> "$LOCK_CNT"
exit 0
EOF
chmod +x "$tmp/lock-count.sh"
export LOCK_CNT="$tmp/lock-cnt"
cache_reads() {
    local i
    for i in 1 2 3 4 5 6 7 8; do TICKET_STATUS_QUEUE_LOCK="$tmp/lock-count.sh" ts_worker_state "$tmp/batch/ACME-1-N1-leg.md" >/dev/null; done
}
lock_calls() { grep -c . "$LOCK_CNT"; }
lock_bad() { grep -cvF "status	$tmp/batch/ACME-1-N1-leg.md" "$LOCK_CNT"; }
: > "$LOCK_CNT"
cache_reads
check "state cache: without a cache every read asks the lock" "$(lock_calls)" 8
check "state cache: every lock call is a status read of the document" "$(lock_bad)" 0
: > "$LOCK_CNT"
TS_STATE_CACHE_FILE="$tmp/state-cache"
: > "$TS_STATE_CACHE_FILE"
cache_reads
check "state cache: with a cache the lock is asked once" "$(lock_calls)" 1
check "state cache: the one lock call is a status read of the document" "$(lock_bad)" 0
check "state cache: the cached answer equals the live answer" "$(ts_worker_state "$tmp/batch/ACME-1-N1-leg.md")" "$(TS_STATE_CACHE_FILE='' TICKET_STATUS_QUEUE_LOCK="$tmp/lock-count.sh" ts_worker_state "$tmp/batch/ACME-1-N1-leg.md")"
TS_STATE_CACHE_FILE=""

gate_reads() {
    local i
    # shellcheck disable=SC2329  # called by ts_scan_gate
    ghq_scan_token() { echo tok; }
    # shellcheck disable=SC2329  # called by ts_scan_gate
    ghq_scan_gate_routed() { printf '%s\n' "$*" >> "$tmp/gate-cnt"; echo "QUOTA-PAUSE"; return "$GATE_RC"; }
    : > "$tmp/gate-cnt"
    for i in 1 2 3 4 5; do ts_scan_gate ACME graphql core >/dev/null 2>&1; done
    grep -c . "$tmp/gate-cnt"
}
GATE_RC=0
gate_seq=$(TS_GATE_MEMO_SECONDS=60; gate_reads >/dev/null; tr '\n' , < "$tmp/gate-cnt")
check "gate memo: one pass asks the graphql bucket then the core bucket for the caller" "$gate_seq" "tok graphql ACME,tok core ACME,"
check "gate memo: without a memo every call asks the gate for each bucket" "$(gate_reads)" 10
check "gate memo: with a memo one pass asks the gate once per bucket" "$(TS_GATE_MEMO_SECONDS=60; gate_reads)" 2
check "gate memo: a leading-zero window still counts as decimal" "$(TS_GATE_MEMO_SECONDS=08; gate_reads)" 2
check "gate memo: a non-numeric window means no memo" "$(TS_GATE_MEMO_SECONDS=abc; gate_reads)" 10
check "gate memo: a negative window means no memo" "$(TS_GATE_MEMO_SECONDS=-5; gate_reads)" 10
check "gate memo: a zero-padded window still counts" "$(TS_GATE_MEMO_SECONDS=0000060; gate_reads)" 2
check "gate memo: a long zero-padded window still counts" "$(TS_GATE_MEMO_SECONDS=000000000000000000000060; gate_reads)" 2
check "gate memo: the largest accepted window still counts" "$(TS_GATE_MEMO_SECONDS=999999; gate_reads)" 2
check "gate memo: a window one past the largest means no memo" "$(TS_GATE_MEMO_SECONDS=1000000; gate_reads)" 10
check "gate memo: an all-zero window means no memo" "$(TS_GATE_MEMO_SECONDS=000; gate_reads)" 10
check "gate memo: an oversized window means no memo" "$(TS_GATE_MEMO_SECONDS=99999999999999999999; gate_reads)" 10
GATE_RC=75
check "gate memo: a paused gate is asked again every time" "$(TS_GATE_MEMO_SECONDS=60; gate_reads)" 5
GATE_RC=0

memo_calls="$tmp/memo-calls"
: > "$memo_calls"
memo_fn() { echo x >> "$memo_calls"; printf 'out-%s\n' "$1"; return "${MEMO_RC:-0}"; }
TS_MEMO_DIR=""
check "memo: without a memo dir the call runs every time" "$(_ts_memo_run memo_fn a >/dev/null; _ts_memo_run memo_fn a >/dev/null; wc -l < "$memo_calls" | tr -d ' ')" 2
: > "$memo_calls"
TS_MEMO_DIR="$tmp/memo"; mkdir -p "$TS_MEMO_DIR"
first=$(_ts_memo_run memo_fn a)
second=$(_ts_memo_run memo_fn a)
check "memo: a repeat call replays the same output" "$second" "$first"
check "memo: a repeat call does not run the function again" "$(wc -l < "$memo_calls" | tr -d ' ')" 1
check "memo: other arguments run on their own" "$(_ts_memo_run memo_fn b)" out-b
MEMO_RC=1
: > "$memo_calls"
_ts_memo_run memo_fn c >/dev/null; rc1=$?
_ts_memo_run memo_fn c >/dev/null
check "memo: a failure keeps its exit status" "$rc1" 1
check "memo: a failure is not remembered" "$(wc -l < "$memo_calls" | tr -d ' ')" 2
MEMO_RC=0
TS_MEMO_DIR=""

gs="$tmp/gonesweep"
mkdir -p "$gs/bin" "$gs/state/workers" "$gs/root"
printf -- '- 10:00 LIVE — started\n' > "$gs/worker.md"
printf '[{"number":7,"title":"fix: [ACME-9601] x","headRefOid":"abc123","baseRefName":"main","reviewDecision":"","statusCheckRollup":[{"__typename":"CheckRun","name":"shell-unit","status":"IN_PROGRESS","conclusion":""}]}]\n' > "$gs/prs.json"
cat > "$gs/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "pr list") case " $* " in *" merged "*) echo '[]' ;; *) cat "$GS/prs.json" ;; esac ;;
    "pr checks") echo '[{"bucket":"pending","name":"shell-unit"}]' ;;
    "api repos/{owner}/{repo}/commits/"*) echo '{"check_runs":[]}' ;;
    "api graphql")
        case " $* " in *" number="*) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}'; exit 0 ;; esac
        echo '{"data":{"repository":{"pullRequests":{"pageInfo":{"hasNextPage":false},"nodes":[{"number":7,"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]},"commits":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}]}}]}}}}' ;;
    "api repos/{owner}/{repo}/rules/branches/"*) echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"shell-unit"}]}}]' ;;
    "api repos/{owner}/{repo}/branches/"*) echo "gh: Branch not protected (HTTP 404)" >&2; exit 1 ;;
    *) echo "gh stub: unexpected $*" >&2; exit 1 ;;
esac
EOF
cat > "$gs/jira.sh" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    get) echo '{"fields":{"status":{"name":"IN CI"},"issuetype":{"name":"Task"},"labels":[]}}' ;;
    list) printf 'ACME-9601\tTask\tIN CI\n' ;;
    comment) echo 5001 ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$gs/bin/gh" "$gs/jira.sh"
gsweep() {
    env -u TS_SNAPSHOT_DIR -u TS_EVENT -u HIMMEL_CONSOLE_DOC -u GH_TOKEN -u GITHUB_TOKEN -u GH_REPO \
        PATH="$gs/bin:$base_path" GS="$gs" JIRA_PROJECT_KEY=ACME TICKET_STATUS_STATE_DIR="$gs/state" \
        TICKET_STATUS_QUEUE_LOCK="$1" WORKER_SESSION_JIRA_CLI="$gs/jira.sh" \
        TICK_TRACKER_MIRROR_DIR="$gs/mirror" HIMMEL_RELEASE_STATE_DIR="$gs/release" \
        HIMMEL_ADMISSIONS_LEDGER="$gs/admissions.jsonl" HANDOVER_DIR="$gs/hroot" USER_SLUG=gsslug \
        GH_READ_ENV_ROOT="$gs/root" HIMMEL_SECRETS_KEYRING=off \
        bash "$HERE/../handover/chief-kit/status-sweep.sh" --repo acme/repo
}
gsrec="$gs/state/workers/ACME-9601.json"
gthree() {
    local out n i
    funnels=0 rewrites=0
    jq -nc --arg d "$gs/worker.md" '{key:"ACME-9601",doc:$d,docs:[$d],lock_seen:true,lock_gone_sweeps:0,prs:{}}' > "$gsrec"
    for i in 1 2 3; do
        jq -c '.last_event_ts = "unwritten"' "$gsrec" > "$gsrec.t" && mv "$gsrec.t" "$gsrec"
        out=$(gsweep "$1" 2>&1)
        n=$(sed -nE 's/.*funnel=([0-9]+).*/\1/p' <<<"$out")
        check "9801 sweep $i prints a funnel count" "${n:+yes}" yes
        funnels=$((funnels + ${n:-0}))
        [ "$(jq -r .last_event_ts "$gsrec")" = unwritten ] || rewrites=$((rewrites + 1))
    done
}
gthree "$tmp/lock-free.sh"
check "9801 three sweeps over a gone worker: two funnel calls" "$funnels" 2
check "9801 three sweeps over a gone worker: two record rewrites" "$rewrites" 2
check "9801 the gone count is capped at 2" "$(jq -r '"\(.state)/\(.lock_gone_sweeps)"' "$gsrec")" wrapped/2
gthree "$tmp/lock-held.sh"
check "9801 control: a held lock is not counted" "$(jq -r '"\(.state)/\(.lock_gone_sweeps)"' "$gsrec")" live/0

printf -- '- 10:00 READY\n- 10:05 SUCCESSION\303\251\n' > "$tmp/lang-word.md"
printf -- '- 10:00 READY\n- 10:05 SUCCESSION: next\n- 10:06 note\n' > "$tmp/lang-next.md"
cat > "$tmp/lang-read.sh" <<'SH'
. "$1/ticket-status.sh"
if [[ "$(sed -n '2s/^- 10:05 //p' "$2/lang-word.md")" =~ ^SUCCESSION([^A-Za-z0-9-]|$) ]]; then want=SUCCESSION; else want=READY; fi
[ "$(ts_marker_newest "$2/lang-word.md")" = "$want" ] && echo word
[ "$(ts_marker_newest "$2/lang-next.md")" = SUCCESSION ] && echo next
SH
for lang_set in C C.UTF-8 en_US.UTF-8; do
    check "14303 $lang_set: a succession is read in the caller's language" "$(env LC_ALL="$lang_set" bash "$tmp/lang-read.sh" "$HERE" "$tmp" 2>/dev/null | tr '\n' ' ')" "word next "
done

err="$(env LC_ALL=xx_NONE bash -s -- "$HERE/ticket-status.sh" "$tmp/lang-next.md" 2>&1 <<'SH'
. "$1" && due=$(ts_await_due 2026-01-01T00:00:00Z chief 2026-01-02)
echo "due: $due $?"
echo "newest: $(ts_marker_newest "$2")"
SH
)"
check "with a missing language ts_await_due still gives the due date" "$(grep '^due: ' <<< "$err")" "due: 2026-01-02T23:59:59Z 0"
check "with a missing language ts_marker_newest still finds the newest" "$(grep '^newest: ' <<< "$err")" "newest: SUCCESSION"
check "neither function switches the language of bash itself" "$(grep -c ': line [0-9]*: .*setlocale' <<< "$err")" 0

if [ "$fails" -eq 0 ]; then
    echo "PASS - test-ticket-status.sh"
else
    echo "FAIL - test-ticket-status.sh: $fails failure(s)"
    exit 1
fi
