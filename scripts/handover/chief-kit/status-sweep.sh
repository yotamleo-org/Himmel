#!/usr/bin/env bash
# scripts/handover/chief-kit/status-sweep.sh - the drift net under the event
# funnel. An event moves a ticket's Jira status at once; this sweep catches what
# no event announced: a PR closed or reopened in the UI, a worker whose lock
# vanished. It never writes a status or the worker record itself.
#
# Usage: status-sweep.sh [--repo <owner/repo>] [--snapshot-out <dir>]   (default this checkout's origin)
#
# --snapshot-out <dir> keeps the sweep's snapshot files (prs.json, threads.tsv,
# rows-<pr>.tsv, prows-<pr>.tsv, jira.tsv) in <dir> once all of them were read, so a
# status-drift.sh --snapshot pass after it makes no PR call of its own. An unknown or
# busy sweep keeps none, and neither does one whose parent folder of <dir> is gone.
#
# A ticket whose recorded open PR is not in that repo (a fork PR) is left as it is,
# never moved back to In Progress or To Do.
#
# One batched snapshot per sweep (one `gh pr list` with the check rollup, one
# GraphQL read of the review threads and check apps, one JQL search); the
# per-key dry derive (scripts/lib/ticket-status.sh, TS_SNAPSHOT_DIR) then costs
# no further call. A key goes to the funnel (worker-jira-status.sh --event sweep)
# only when its dry derive differs from Jira, or its liveness class or lock
# counters changed. A failed, partial or saturated read makes the sweep
# `unknown`: nothing moves and one `sweep miss` row is logged. So does a GitHub out
# (ts_scan_gate before the snapshot): its QUOTA-PAUSE or GH-STALL line goes to stderr
# and the sweep reads nothing, `unknown (snapshot gh)`.
#
# A sweep stops at TICKET_STATUS_SWEEP_BUDGET seconds (default 60) and saves the
# first unserved key in <state>/sweep/cursor; the next sweep resumes there, and a
# fully served sweep clears it. The last line lists up to five failed=KEY/event/stage
# entries and ,+N for the rest. A new sweep failure signature or any fresh failure
# from another caller sets wake=1. Snapshots leave other callers' events unread.
#
# Env: TICKET_STATUS_STATE_DIR, TICKET_STATUS_SWEEP_BUDGET, TICKET_STATUS_SWEEP_GRACE
# (hard cap = budget + grace, default 60), JIRA_PROJECT_KEY (default HIMMEL); the
# rest is read by the lib.
#
# Platform guard: POSIX bash 3.2+ (shell-only harness).
# shellcheck disable=SC2034  # TS_SNAPSHOT_DIR and TS_EVENT are read by the sourced lib
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh"
git_env_scrub
command -v jq >/dev/null 2>&1 || { echo "status-sweep: jq not found (continuing; nothing swept)" >&2; exit 0; }
# shellcheck source=../../lib/ticket-status.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/ticket-status.sh"
# shellcheck source=../../lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/timeout-bin.sh"
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
if [ "$GH_READ_BIN" != gh ]; then
    # shellcheck source=../../lib/gh-read.sh
    # shellcheck disable=SC1091
    . "$GH_READ_BIN"
    GH_READ_QUIET=1 gh_read_init
fi

export LC_ALL=C
REPO="" SNAP_OUT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo) [ "$#" -ge 2 ] || { echo "status-sweep: --repo needs a value" >&2; exit 2; }; REPO="$2"; shift 2 ;;
        --snapshot-out) [ "$#" -ge 2 ] || { echo "status-sweep: --snapshot-out needs a value" >&2; exit 2; }; SNAP_OUT="$2"; shift 2 ;;
        *) echo "usage: status-sweep.sh [--repo <owner/repo>] [--snapshot-out <dir>]" >&2; exit 2 ;;
    esac
done
# shellcheck source=../../lib/env-value.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/env-value.sh"
# shellcheck disable=SC2329  # called by name through env_value
origin_slug() { git -C "$HERE" remote get-url origin | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##'; }
[ -n "$REPO" ] || REPO=$(env_value HIMMEL_REPO origin_slug) || { echo "status-sweep: cannot resolve the himmel repo; pass --repo <owner/repo>" >&2; exit 2; }
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "status-sweep: '$REPO' is not an owner/repo" >&2; exit 2; }
export GH_REPO="$REPO"
BUDGET="${TICKET_STATUS_SWEEP_BUDGET:-60}"
case "$BUDGET" in ''|*[!0-9]*) BUDGET=60 ;; esac
STATE="$(ts_state_dir)"
SDIR="$STATE/sweep"
LOG="$STATE/status-events.jsonl"
mkdir -p "$SDIR" 2>/dev/null || { echo "status-sweep: cannot create $SDIR (continuing; nothing swept)" >&2; exit 0; }

GRACE="${TICKET_STATUS_SWEEP_GRACE:-60}"
case "$GRACE" in ''|*[!0-9]*) GRACE=60 ;; esac
if [ -z "${TICKET_STATUS_SWEEP_IN_BUDGET:-}" ] && [ -n "$_TIMEOUT_BIN" ]; then
    rc=0
    TICKET_STATUS_SWEEP_IN_BUDGET=1 "$_TIMEOUT_BIN" -k 2 $((BUDGET + GRACE)) bash "${BASH_SOURCE[0]}" --repo "$REPO" ${SNAP_OUT:+--snapshot-out "$SNAP_OUT"} || rc=$?
    case "$rc" in
        2) exit 2 ;;
        124|137)
            status_event event=sweep key=- result=miss stage=timeout
            prev=$(cat "$SDIR/wake-sig" 2>/dev/null) # swallow-ok: no prior signature reads empty, so the first timeout wakes
            wake=0
            [ "$prev" = timeout ] || { printf 'timeout\n' > "$SDIR/wake-sig"; wake=1; }
            echo "status-sweep: unknown (timeout after $((BUDGET + GRACE))s) keys=0 sig=timeout wake=$wake" ;;
    esac
    exit 0
fi

lock_dir="$SDIR/lock.d"
lock_owner=""
release_mkdir_lock() {
    [ -n "$lock_owner" ] || return 0
    rm -f "$lock_dir/$lock_owner"
    rmdir "$lock_dir" 2>/dev/null || :
}
take_mkdir_lock() {
    local owner pid stamp stale=0 clock
    clock=$(date -u +%s) || return 1
    lock_owner="$$.$clock"
    # prim-ok: this no-flock lease spans the whole sweep, not one with_lock command
    if ! mkdir "$lock_dir" 2>/dev/null; then
        for owner in "$lock_dir"/*; do
            [ -f "$owner" ] || continue
            pid="${owner##*/}"; stamp="${pid#*.}"
            [ "$pid" != "$stamp" ] || return 1
            pid="${pid%%.*}"
            case "$pid:$stamp" in *[!0-9:]*|:*|*:) return 1 ;; esac
            [ "$pid" -gt 0 ] || return 1
            if [ $((clock - 10#$stamp)) -lt 300 ] && kill -0 "$pid" 2>/dev/null; then return 1; fi
            rm -f "$owner" || return 1
            stale=1
        done
        if [ "$stale" = 0 ]; then
            # swallow-ok: GNU/BSD stat fallback; an unreadable age refuses the lock
            stamp=$(stat -c %Y "$lock_dir" 2>/dev/null || stat -f %m "$lock_dir" 2>/dev/null) || return 1
            [ $((clock - stamp)) -ge 300 ] || return 1
        fi
        # prim-ok: atomic reacquisition after stale-owner cleanup, held until script exit
        rmdir "$lock_dir" 2>/dev/null && mkdir "$lock_dir" 2>/dev/null || return 1
    fi
    printf '\n' > "$lock_dir/$lock_owner" || return 1
    set -- "$lock_dir"/*
    if [ "$#" -ne 1 ] || [ "$1" != "$lock_dir/$lock_owner" ]; then
        release_mkdir_lock
        return 1
    fi
}
if command -v flock >/dev/null 2>&1; then
    exec 8>>"$SDIR/lock"
    lock_rc=0
    flock -n 8 || lock_rc=$? # prim-ok: a non-blocking single-instance guard, not a wait
    case "$lock_rc" in
        0) ;;
        1) echo "status-sweep: busy (another sweep holds the lock) wake=0"; exit 0 ;;
        *) echo "status-sweep: cannot take the lock $SDIR/lock (lock call exit $lock_rc); nothing swept" >&2; exit 2 ;;
    esac
elif ! take_mkdir_lock; then
    echo "status-sweep: busy (another sweep holds the lock) wake=0"
    exit 0
else
    trap release_mkdir_lock EXIT
fi

snap="$(tmpdir)" || { echo "status-sweep: mktemp failed (continuing; nothing swept)" >&2; exit 0; }
SNAP_OK=""
trap '[ -z "$SNAP_OK" ] || { { [ -d "$SNAP_OUT" ] || mkdir "$SNAP_OUT"; } && cp "$snap"/* "$SNAP_OUT"/; } 2>/dev/null; rm -rf "$snap"; release_mkdir_lock' EXIT
T0=$SECONDS

bounded() {
    local s=$1
    shift
    if [ -n "$_TIMEOUT_BIN" ]; then "$_TIMEOUT_BIN" -k 2 "$s" "$@"; else "$@"; fi
}

outside_repo() {
    local n t
    for n in $(jq -r '(.prs // {}) | to_entries[] | select(.value.open != false) | .key' <<<"$TS_REC"); do
        t=$(GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" pr view "$n" --json title -q .title 2>/dev/null) || return 0 # swallow-ok: an unreadable PR is not proof it is this repo's, so the key is left unchanged
        [ "$(ticket_key_from_title "$t")" = "$1" ] || return 0
    done
    return 1
}

off_ladder_record_stale() {
    local doc rstate
    ts_record_read "$1" || return 1
    rstate=$(jq -r '.state // ""' <<<"$TS_REC")
    case "$rstate" in live|idle|IDLE-HELD|parked) ;; *) return 1 ;; esac
    doc=$(jq -r '.doc // ""' <<<"$TS_REC")
    [ -n "$doc" ] || return 1
    case "$(ts_worker_state "$doc")" in wrapped|unknown) return 0 ;; esac
    return 1
}

fails=""
add_fail() { fails="$fails$1:$2:$3"$'\n'; }
failed="" failed_count=0 other_misses=0 events_seen=""
add_failed_key() {
    failed_count=$((failed_count + 1))
    if [ "$failed_count" -le 5 ]; then failed="${failed:+$failed,}$1/$2/$3"; fi
}

report_other_misses() {
    local seen count=0 rows key event stage
    [ ! -f "$LOG" ] || count=$(wc -l < "$LOG") || return 1
    count=$((count + 0))
    seen=$count
    [ ! -f "$SDIR/events-seen" ] || read -r seen < "$SDIR/events-seen"
    [[ "$seen" =~ ^[0-9]+$ ]] && [ "$seen" -le "$count" ] || seen=0
    if [ "$seen" -lt "$count" ]; then
        rows=$(sed -n "$((seen + 1)),${count}p" "$LOG" | jq -Rr '
            fromjson? | select(.event != "sweep" and (.result == "miss" or .result == "deferred"))
            | [.key, .event, .stage] | @tsv') || return 1
        while IFS=$'\t' read -r key event stage; do
            [ -n "$key" ] || continue
            add_failed_key "$key" "$event" "$stage"
            other_misses=1
        done <<< "$rows"
    fi
    events_seen=$count
}
[ -n "$SNAP_OUT" ] || report_other_misses || echo "WARN status-sweep: could not report status events from $LOG" >&2

finish() {
    local set sig prev wake=0
    set=$(printf '%s' "$fails" | sed '/^$/d' | sort -u)
    sig=$(printf '%s' "$set" | cksum | awk '{ print $1 }')
    prev=$(cat "$SDIR/wake-sig" 2>/dev/null) # swallow-ok: no prior signature reads empty, so the first sweep wakes
    if [ -z "$set" ]; then
        rm -f "$SDIR/wake-sig"
    elif [ "$sig" != "$prev" ]; then
        printf '%s\n' "$sig" > "$SDIR/wake-sig"
        wake=1
    fi
    if [ "$other_misses" = 1 ]; then wake=1; fi
    if [ "$failed_count" -gt 5 ]; then failed="$failed,+$((failed_count - 5))"; fi
    echo "status-sweep: $1${failed:+ failed=$failed} sig=${set:+$sig} wake=$wake" || exit 1
    if [ -n "$events_seen" ]; then
        printf '%s\n' "$events_seen" > "$SDIR/events-seen" || echo "WARN status-sweep: could not save events-seen" >&2
    fi
    exit 0
}

unknown() {
    status_event event=sweep key=- result=miss stage="$1"
    add_fail miss "$1" -
    finish "unknown (snapshot $1) keys=0"
}

read_overflow_checks() {
    local head out
    head=$(jq -r --argjson n "$1" '.[] | select(.number == $n) | .headRefOid // empty' "$snap/prs.json") || return 1
    [ -n "$head" ] || return 1
    out=$(GH_READ_QUIET=1 GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" pr checks "$1" --json bucket,name 2>&1) # swallow-ok: gh exits non-zero on a red or pending check; the JSON parse below is the check
    jq -r '.[] | "\(.bucket)\t\(.name)"' <<<"$out" > "$snap/rows-$1.tsv" 2>/dev/null || return 1
    out=$(GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" api "repos/{owner}/{repo}/commits/$head/check-runs?per_page=100" --paginate 2>/dev/null) || return 1 # swallow-ok: stderr only; a failed read returns 1 and the caller marks the sweep unknown
    jq -r '.check_runs[] | if .id == null then error("check-run with no id") else "\(if .status != "completed" then "pending" elif (.conclusion == "success" or .conclusion == "neutral" or .conclusion == "skipped") then "pass" elif .conclusion == "cancelled" then "cancel" else "fail" end)\t\(.name)\t\(.app.id // "")\t\(.started_at // "")\t\(.id)" end' \
        <<<"$out" > "$snap/prows-$1.tsv" 2>/dev/null || return 1
    [ "$(GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" pr view "$1" --json headRefOid -q .headRefOid 2>/dev/null)" = "$head" ] # swallow-ok: an unreadable head is a mismatch, so the caller marks the sweep unknown
}

ts_scan_gate status-sweep graphql core || unknown gh
GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" pr list --state open --limit 300 \
    --json number,title,headRefOid,baseRefName,reviewDecision,statusCheckRollup > "$snap/prs.json" 2>/dev/null || unknown gh
n=$(jq 'length' "$snap/prs.json" 2>/dev/null) || unknown gh # swallow-ok: a failed count is the unknown branch on this line
case "$n" in ''|*[!0-9]*) unknown gh ;; esac
[ "$n" -lt 300 ] || unknown pr-limit

# shellcheck disable=SC2016  # $owner/$name are GraphQL variables
GH_READ_NO_MAIN_FALLBACK=1 bounded 30 "$GH_READ_BIN" api graphql -F owner='{owner}' -F name='{repo}' -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){pullRequests(states:OPEN,first:100){pageInfo{hasNextPage} nodes{number reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved}} commits(last:1){nodes{commit{statusCheckRollup{contexts(first:100){pageInfo{hasNextPage} nodes{__typename ... on CheckRun{databaseId name checkSuite{app{databaseId}} status conclusion startedAt}}}}}}}}}}}' \
    > "$snap/graphql.json" 2>/dev/null || unknown gh
jq -r '.data.repository.pullRequests as $p
    | if ($p.pageInfo.hasNextPage != false) or ($p.nodes | any(.reviewThreads.pageInfo.hasNextPage != false))
      then error("more pages")
      else $p.nodes[] | [.number, ([.reviewThreads.nodes[] | select(.isResolved | not)] | length)] | @tsv end' \
    "$snap/graphql.json" > "$snap/threads.tsv" 2>/dev/null || unknown gh
over=$(jq -r '.data.repository.pullRequests.nodes[]
    | select((.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo.hasNextPage // false) != false) | .number' \
    "$snap/graphql.json" 2>/dev/null) || unknown gh

for num in $(jq -r '.[].number' "$snap/prs.json"); do : > "$snap/rows-$num.tsv"; : > "$snap/prows-$num.tsv"; done
jq -r '.[] | .number as $n | (.statusCheckRollup // [])[]
    | [$n,
       (if .__typename == "StatusContext"
        then ({SUCCESS: "pass", PENDING: "pending", EXPECTED: "pending"}[.state] // "fail")
        elif .status != "COMPLETED" then "pending"
        elif (.conclusion == "SUCCESS" or .conclusion == "NEUTRAL") then "pass"
        elif .conclusion == "SKIPPED" then "skipping"
        elif .conclusion == "CANCELLED" then "cancel"
        else "fail" end),
       (.name // .context)] | @tsv' "$snap/prs.json" 2>/dev/null \
    | awk -F'\t' -v d="$snap" '{ f = d "/rows-" $1 ".tsv"; sub(/^[^\t]*\t/, ""); print >> f; close(f) }'
[ "${PIPESTATUS[0]}${PIPESTATUS[1]}" = 00 ] || unknown gh
jq -r '.data.repository.pullRequests.nodes[] | .number as $n
    | (.commits.nodes[0].commit.statusCheckRollup.contexts.nodes // [])[] | select(.__typename == "CheckRun" and .databaseId != null)
    | [$n,
       (if .status != "COMPLETED" then "pending"
        elif (.conclusion == "SUCCESS" or .conclusion == "NEUTRAL" or .conclusion == "SKIPPED") then "pass"
        elif .conclusion == "CANCELLED" then "cancel" else "fail" end),
       .name, (.checkSuite.app.databaseId // ""), (.startedAt // ""), .databaseId] | @tsv' "$snap/graphql.json" 2>/dev/null \
    | awk -F'\t' -v d="$snap" '{ f = d "/prows-" $1 ".tsv"; sub(/^[^\t]*\t/, ""); print >> f; close(f) }'
[ "${PIPESTATUS[0]}${PIPESTATUS[1]}" = 00 ] || unknown gh
for num in $over; do read_overflow_checks "$num" || unknown gh; done

KEY_RE='^[A-Za-z][A-Za-z0-9]*-[0-9]+$'
pr_keys=$(jq -r '.[].title' "$snap/prs.json" 2>/dev/null | while IFS= read -r title; do ticket_key_from_title "$title"; done | sort -u) # swallow-ok: prs.json parsed above; a title without a key adds no key
shopt -s nullglob
recfiles=("$STATE"/workers/*.json)
shopt -u nullglob
rec_all="" rec_live=""
if [ "${#recfiles[@]}" -gt 0 ]; then
    if ! rec_tsv=$(jq -r '[(.key // ""), (.state // "")] | @tsv' "${recfiles[@]}" 2>/dev/null); then
        rec_tsv=""
        for f in "${recfiles[@]}"; do
            rec_tsv="$rec_tsv$(jq -r '[(.key // ""), (.state // "")] | @tsv' "$f" 2>/dev/null)"$'\n' # swallow-ok: an unreadable record leaves its key out of the set; its PR or Jira status still adds it
        done
    fi
    rec_all=$(printf '%s\n' "$rec_tsv" | awk -F'\t' '$1 != "" { print $1 }' | sort -u)
    rec_live=$(printf '%s\n' "$rec_tsv" | awk -F'\t' '$1 != "" && $2 != "wrapped" { print $1 }' | sort -u)
fi
logged=""
[ ! -r "$LOG" ] || logged=$(jq -Rr 'fromjson? | .key // empty' "$LOG" 2>/dev/null | sort -u) # swallow-ok: an unreadable log only narrows the ladder-status keys that have a log row

seed=$(printf '%s\n%s\n' "$pr_keys" "$rec_live" | grep -E "^${JIRA_PROJECT_KEY:-HIMMEL}-[0-9]+\$" | sort -u)
jql="project = ${JIRA_PROJECT_KEY:-HIMMEL} AND status in (\"In Progress\",\"In Review\",\"IN CI\")"
jira_rows() {
    ts_jira list --jql "$1" --limit 300 </dev/null 2>/dev/null | awk -F'\t' '$1 ~ /^[A-Za-z][A-Za-z0-9]*-[0-9]+$/ && NF >= 3 { print $1 "\t" $2 "\t" $3 }' > "$snap/jira.part"
    [ "${PIPESTATUS[0]}${PIPESTATUS[1]}" = 00 ] || unknown jira
    [ "$(wc -l < "$snap/jira.part")" -lt 300 ] || unknown jira-limit
    cat "$snap/jira.part" >> "$snap/jira.all" || unknown jira
}
: > "$snap/jira.all"
batches=$(printf '%s\n' "$seed" | xargs -n 100) || unknown jira
first=1
while IFS= read -r batch; do
    [ -n "$batch" ] || continue
    if [ "$first" = 1 ]; then jira_rows "key in ($batch) OR ($jql)"; else jira_rows "key in ($batch)"; fi
    first=0
done <<< "${batches// /,}"
[ "$first" = 0 ] || jira_rows "$jql"
awk -F'\t' '!($1 in row) { order[++n] = $1 } { row[$1] = $0 } END { for (i = 1; i <= n; i++) print row[order[i]] }' "$snap/jira.all" > "$snap/jira.tsv" || unknown jira
[ -z "$SNAP_OUT" ] || SNAP_OK=1

ladder=$(awk -F'\t' '$3 == "In Progress" || $3 == "In Review" || $3 == "IN CI" { print $1 }' "$snap/jira.tsv" | sort -u)
owned_ladder=$(printf '%s\n%s\n' "$rec_all" "$logged" | grep -E "$KEY_RE" | sort -u | comm -12 - <(printf '%s\n' "$ladder"))
keys=$(printf '%s\n%s\n' "$seed" "$owned_ladder" | grep -E "$KEY_RE" | sort -u)

cursor=$(cat "$SDIR/cursor" 2>/dev/null) # swallow-ok: no cursor file means start from the first key
[ -z "$cursor" ] || keys=$(printf '%s\n' "$keys" | awk -v c="$cursor" '$0 >= c')

total=0 served=0 moved=0 miss=0 funnel=0 next=""
run_funnel() {
    local before=0 outcome=""
    funnel=$((funnel + 1))
    [ ! -e "$LOG" ] || before=$(wc -l < "$LOG")
    bash "$HERE/worker-jira-status.sh" "$1" --event sweep --repo "$REPO" >/dev/null 2>&1
    [ ! -e "$LOG" ] || outcome=$(tail -n "+$((before + 1))" "$LOG" | jq -rs --arg k "$1" \
        '[.[] | select(.key == $k and .event == "sweep")] | ((map(select(.result == "miss" or .result == "deferred")) | first) // last) | select(. != null) | [.result, (.stage // "")] | @tsv' 2>/dev/null)
    [ -n "$outcome" ] || outcome=$'miss\tno-row'
    case "${outcome%%$'\t'*}" in
        moved) moved=$((moved + 1)) ;;
        miss|deferred)
            miss=$((miss + 1))
            add_failed_key "$1" sweep "${outcome#*$'\t'}"
            if [ "$outcome" = $'miss\tcomment' ]; then echo "status-sweep: $1 worker comment not written" >&2
            else echo "status-sweep: $1 status not synced (${outcome//$'\t'/ })" >&2; fi
            add_fail "${outcome%%$'\t'*}" "${outcome#*$'\t'}" "$2" ;;
    esac
}
while IFS= read -r key; do
    [ -n "$key" ] || continue
    if [ "$served" -gt 0 ] && [ $((SECONDS - T0)) -ge "$BUDGET" ]; then next=$key; break; fi
    served=$((served + 1))
    TS_SNAPSHOT_DIR="$snap" TS_EVENT=sweep
    ts_derive "$key"
    if [ "$TS_DERIVED" = no-write ]; then
        if [ "$TS_RESULT" = miss ]; then
            miss=$((miss + 1))
            add_failed_key "$key" sweep "${TS_STAGE:-}"
            add_fail miss "${TS_STAGE:-}" "$TS_WORKER_STATE"
        elif [ "$TS_RULE" = D0 ] && off_ladder_record_stale "$key"; then
            TS_SNAPSHOT_DIR="" TS_EVENT=""
            run_funnel "$key" "$TS_WORKER_STATE"
            continue
        fi
        TS_SNAPSHOT_DIR="" TS_EVENT=""
        continue
    fi
    rec_view=$(jq -r '[(.state // ""), (.lock_seen // false), (.lock_gone_sweeps // 0)] | @tsv' <<<"$TS_REC")
    state_now="$TS_WORKER_STATE" class_now="$TS_WORKER_STATE" derived="$TS_DERIVED" jstatus="$TS_J_STATUS"
    want="$state_now"$'\t'"$TS_LOCK_SEEN"$'\t'"$TS_GONE"
    TS_SNAPSHOT_DIR="" TS_EVENT=""
    if [ "$derived" = "$jstatus" ] && [ "$rec_view" = "$want" ]; then continue; fi
    case "$TS_RULE" in D5|D5c|D6) ! outside_repo "$key" || continue ;; esac
    run_funnel "$key" "$class_now"
done <<<"$keys"
total=$(printf '%s\n' "$keys" | grep -c .)

if [ -n "$next" ]; then printf '%s\n' "$next" > "$SDIR/cursor"; else rm -f "$SDIR/cursor"; fi
finish "keys=$total served=$served moved=$moved miss=$miss funnel=$funnel${next:+ cursor=$next}"
