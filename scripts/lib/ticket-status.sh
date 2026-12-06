#!/usr/bin/env bash
# scripts/lib/ticket-status.sh — SOURCED. A ticket's Jira status DERIVED from
# its current ship-flow state, plus the per-ticket worker record and the outcome
# log. The funnel (scripts/handover/chief-kit/worker-jira-status.sh) is the only
# writer of the status and of the record; everything here reads, except
# ts_record_write and status_event, which the funnel calls under its per-key
# flock.
#
#   ticket_key_from_title <title>   the FIRST [KEY] in a PR title; rc 1 = none.
#                                   Every caller associates a PR with a ticket
#                                   through this one function.
#   ts_derive <KEY>                 reads the inputs fresh and sets:
#     TS_DERIVED   a ladder status, or "no-write"
#     TS_RULE      D0..D7 (D0e = Epic, D4b = done-pending)
#     TS_RESULT    for no-write: skip | miss
#     TS_STAGE     for a miss: the input that could not be read
#     TS_J_STATUS  the Jira status the derive saw; TS_HEADS the "<pr>:<head>" list
#     TS_PR_STATE  "<pr>\t<head>\t<class>\t<red latch>" per open PR
#     TS_WORKER_STATE  live | idle | IDLE-HELD | parked | wrapped | unknown | none
#                  wrapped: the doc's newest marker is WRAPPED or HALTED (HALTED is an end marker like
#                  WRAPPED, and the marker may carry text after it), or its lock was seen held and then
#                  found gone on two sweeps
#     TS_OWNER_DOC the doc of another recorded worker that holds its lock while the
#                  recorded owner has ended; "" otherwise
#   status_event <k=v>...           one JSON row in status-events.jsonl
#   ts_worker_comment <KEY> <status> <move>
#                                   keeps the WORKER Jira comment current: edited in
#                                   place by id, one new post when it has no id or the
#                                   edit 404s, nothing written for an unchanged class.
#                                   Sets TS_CID and TS_CHASH for the record.
#   ts_scan_gate <caller> <bucket>...
#                                   the scan gate (gh-quota.sh ghq_scan_gate) on each GitHub
#                                   bucket the caller spends, on the token its reads ride
#                                   (ghq_scan_token: read for ticket-status's own reads when
#                                   one is configured, else main); rc 0 proceed, rc 75
#                                   paused with its QUOTA-PAUSE or GH-STALL line on stderr. Its
#                                   readings live in HIMMEL_QUOTA_DIR, else <state dir>/quota:
#                                   the same ~/.himmel/state/quota on a station, and a suite's
#                                   own dir when it pins TICKET_STATUS_STATE_DIR.
#
# A live derive (no TS_SNAPSHOT_DIR) that the gate pauses reads no PR: no-write + miss
# stage=gh, so the funnel warns and moves nothing.
#
# A caller that holds one batched snapshot sets TS_SNAPSHOT_DIR (the status sweep,
# chief-kit/status-sweep.sh): the readers then take Jira, the open PRs, their
# checks and their review threads from files in it (jira.tsv, prs.json,
# rows-<pr>.tsv, prows-<pr>.tsv, threads.tsv), so a derive over many keys makes no
# per-key Jira or PR call. TS_EVENT=sweep lets a derive project the lock-gone count.
#
# Rules (first match wins; an unreadable input is no-write + miss, never a move):
#   D0  Jira Done or off the ladder              no-write (only merge-on-green writes Done)
#   D0e an Epic                                  no-write (merge-on-green never touches one)
#   D1  a PR's required check red, or its latch  In Progress
#   D2  CHANGES_REQUESTED or unresolved threads  In Review
#   D3  required checks running or green         IN CI
#   D4  no required check started                In Review
#       (several open PRs: the least advanced wins)
#   D4b no PR, a completes=yes merge row         no-write + miss stage=done-pending
#   D5  no PR, an owner not provably ended       In Progress
#   D5d as D5c, but the merged PR's remainder names its owner (a deferred -> KEY line, or a Remaining:
#       line with `owner: KEY` or an arrow to KEY, or naming a chief step, or an `owed -> chief|operator|proof by
#       YYYY-MM-DD` step, read from the merge row or the PR body): To Do (In Progress for an owner
#       `proof by <date>` on an In Progress ticket), the owner in TS_D5D_OWNER (`chief by 2026-11-22` for an owed step)
#   D5c no PR, the latest merge row contract=no  To Do (a partial: work remains, nobody on it), the wrapped
#       owner's lock released or not
#       or, no merge row at all, a merged PR whose first [KEY] is the ticket
#       (TS_STAGE=merged-no-row, TS_MERGED_PR); an unreadable merged list or merge-row
#       filter is no-write + miss. D5c and D5d need a wrapped owner or no worker doc at all;
#       with no doc they apply only to a ticket at IN CI (any other status is D7, never moved)
#   D6  no PR, the owner WRAPPED or HALTED       To Do (the resume state)
#       and no other recorded worker holds its lock
#   D6n as D6, but the ticket is In Progress and the owner's brief says Completes ticket: no
#       above ## Results: To Do, its lock released or not
#   D7  no PR, no worker doc, not at IN CI or no D5d/D5c   no-write
#
# Env: TICKET_STATUS_STATE_DIR (default ~/.himmel/state), WORKER_SESSION_JIRA_CLI (the Jira
# CLI; an executable or a .js run under node), TICKET_STATUS_QUEUE_LOCK (an
# executable standing in for queue-lock.sh), TICKET_STATUS_PR_LIMIT (default 50),
# QUEUE_LOCK_IDLE_WARN_SECONDS (default 2700). Needs jq and gh. Every GitHub read but the
# classic branch protection (an admin read, so main's) rides the read token through gh-read.sh,
# and a rate-limited read is not retried on main (a scan).
#
# bash 3.2-safe.
# shellcheck disable=SC2034  # the TS_* globals are this lib's outputs, read by the caller

_TS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/required-checks.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$_TS_LIB_DIR/required-checks.sh"
# shellcheck source=scripts/lib/prim.sh
# shellcheck disable=SC1091
. "$_TS_LIB_DIR/prim.sh"
# shellcheck source=scripts/lib/status-marker.sh
# shellcheck disable=SC1091
. "$_TS_LIB_DIR/status-marker.sh"
if ! declare -F gh_read >/dev/null 2>&1; then
    # shellcheck source=scripts/lib/gh-read.sh
    # shellcheck disable=SC1091
    . "$_TS_LIB_DIR/gh-read.sh"
fi

_ts_gh() { GH_READ_NO_MAIN_FALLBACK=1 gh_read "$@"; }

ts_state_dir() { printf '%s' "${TICKET_STATUS_STATE_DIR:-${HOME:-/tmp}/.himmel/state}"; }

ts_scan_gate() {
    local who="$1" bucket line rc tok memo="" win
    shift
    case "${TS_GATE_MEMO_SECONDS:-}" in
        "" | *[!0-9]*) ;;
        *)
            win=${TS_GATE_MEMO_SECONDS#"${TS_GATE_MEMO_SECONDS%%[!0]*}"}
            case "$win" in
                "" | ???????*) ;;
                *) memo="$who $*" ;;
            esac
            ;;
    esac
    if [ -n "$memo" ]; then
        if [ "${TS_GATE_MEMO_KEY:-}" = "$memo" ] && [ "$SECONDS" -lt "${TS_GATE_MEMO_UNTIL:-0}" ]; then return 0; fi
    fi
    if ! declare -F ghq_scan_token >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        . "$_TS_LIB_DIR/gh-quota.sh"
    fi
    tok=$(ghq_scan_token "$who")
    for bucket in "$@"; do
        rc=0
        line=$(HIMMEL_QUOTA_DIR="${HIMMEL_QUOTA_DIR:-$(ts_state_dir)/quota}" ghq_scan_gate_routed "$tok" "$bucket" "$who") || rc=$?
        [ "$rc" -eq 75 ] || continue
        printf '%s\n' "$line" >&2
        return 75
    done
    if [ -n "$memo" ]; then
        TS_GATE_MEMO_KEY=$memo
        TS_GATE_MEMO_UNTIL=$((SECONDS + win))
    fi
    return 0
}

ts_rank() {
    case "$1" in
        "To Do") echo 0 ;;
        "In Progress") echo 1 ;;
        "In Review") echo 2 ;;
        "IN CI") echo 3 ;;
        *) echo -1 ;;
    esac
}

ticket_key_from_title() {
    local re='\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]'
    [[ "$1" =~ $re ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

ticket_keys_from_title() {
    local re='\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]' rest="$1" found=1
    while [[ "$rest" =~ $re ]]; do
        printf '%s\n' "${BASH_REMATCH[1]}"
        rest=${rest#*"${BASH_REMATCH[0]}"}
        found=0
    done
    return "$found"
}

status_event() {
    # shellcheck disable=SC2016  # $ts and $<k> are jq variables
    local dir log kv k line obj='{ts:$ts'
    local args=(--arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)")
    for kv in "$@"; do
        k=${kv%%=*}
        args+=(--arg "$k" "${kv#*=}")
        obj="$obj,$k:\$$k"
    done
    dir=$(ts_state_dir)
    log="$dir/status-events.jsonl"
    mkdir -p "$dir" 2>/dev/null
    if ! line=$(jq -nc "${args[@]}" "$obj}") || ! printf '%s\n' "$line" >> "$log" 2>/dev/null; then
        echo "WARN status-log-unwritable: $log" >&2
    fi
}

ts_jira() {
    local cli="${WORKER_SESSION_JIRA_CLI:-}" common
    if [ -z "$cli" ]; then
        common="$(git -C "$_TS_LIB_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 127
        cli="$(dirname "$common")/scripts/jira/dist/index.js"
    fi
    [ -e "$cli" ] || return 127
    case "$cli" in
        *.js) node "$cli" "$@" ;;
        *) "$cli" "$@" ;;
    esac
}

ts_read_jira() {
    local json row
    TS_J_STATUS=""; TS_J_TYPE=""
    if [ -n "${TS_SNAPSHOT_DIR:-}" ]; then
        row=$(awk -F'\t' -v k="$1" '$1 == k { print $2 "\t" $3; exit }' "$TS_SNAPSHOT_DIR/jira.tsv" 2>/dev/null)
        TS_J_TYPE=${row%%$'\t'*}
        TS_J_STATUS=${row#*$'\t'}
        [ -n "$row" ] && [ -n "$TS_J_STATUS" ] && [ -n "$TS_J_TYPE" ]
        return
    fi
    json=$(ts_jira get "$1" --json 2>/dev/null) || return 1
    TS_J_STATUS=$(jq -r '.fields.status.name // empty' <<<"$json" 2>/dev/null)
    TS_J_TYPE=$(jq -r '.fields.issuetype.name // empty' <<<"$json" 2>/dev/null)
    [ -n "$TS_J_STATUS" ] && [ -n "$TS_J_TYPE" ]
}

ts_read_prs() {
    local limit="${TICKET_STATUS_PR_LIMIT:-50}" json n rows num title head base rd k
    TS_PRS=""
    TS_HEADS=""
    if [ -n "${TS_SNAPSHOT_DIR:-}" ]; then
        limit=300
        json=$(cat "$TS_SNAPSHOT_DIR/prs.json" 2>/dev/null) || { TS_STAGE=gh; return 1; }
    elif [ -n "${TS_OPEN_PRS_JSON:-}" ]; then
        limit=300
        json=$TS_OPEN_PRS_JSON
    else
        json=$(_ts_gh pr list --state open --search "$1 in:title" --limit "$limit" \
            --json number,title,headRefOid,baseRefName,reviewDecision 2>/dev/null) || { TS_STAGE=gh; return 1; }
    fi
    n=$(jq 'length' <<<"$json" 2>/dev/null) || { TS_STAGE=gh; return 1; }
    case "$n" in ''|*[!0-9]*) TS_STAGE=gh; return 1 ;; esac
    [ "$n" -lt "$limit" ] || { TS_STAGE=pr-limit; return 1; }
    rows=$(jq -r 'sort_by(.number) | .[] | [.number, .title, .headRefOid, .baseRefName, (.reviewDecision // "")] | @tsv' <<<"$json" 2>/dev/null) \
        || { TS_STAGE=gh; return 1; }
    while IFS=$'\t' read -r num title head base rd; do
        [ -n "$num" ] || continue
        k=$(ticket_key_from_title "$title") || continue
        [ "$k" = "$1" ] || continue
        TS_PRS="$TS_PRS$num"$'\t'"$head"$'\t'"$base"$'\t'"$rd"$'\n'
        TS_HEADS="${TS_HEADS:+$TS_HEADS,}$num:$head"
    done <<<"$rows"
    return 0
}

_ts_memo_run() {
    local f out rc t
    if [ -z "${TS_MEMO_DIR:-}" ] || [ ! -d "$TS_MEMO_DIR" ]; then "$@"; return; fi
    f="$TS_MEMO_DIR/$(printf '%s\037' "$@" | cksum | tr ' ' _)"
    if [ -f "$f.ok" ]; then cat "$f.out"; return 0; fi
    out=$("$@") && rc=0 || rc=$?
    if [ "$rc" -eq 0 ] && t=$(mktemp "$f.out.XXXXXX" 2>/dev/null); then
        printf '%s\n' "$out" > "$t" && mv "$t" "$f.out" && : > "$f.ok"
    fi
    printf '%s\n' "$out"
    return "$rc"
}

ts_required_set() { _ts_memo_run _ts_required_set_live "$@"; }
ts_pr_class() { _ts_memo_run _ts_pr_class_live "$@"; }
ts_unresolved_threads() { _ts_memo_run _ts_unresolved_threads_live "$@"; }

ts_prefetch_prs() {
    local num head base bases="" rows running=0 limit="${TS_PREFETCH_JOBS:-12}"
    rows=$(cat)
    [ -n "$rows" ] || return 0
    case "$limit" in ''|*[!0-9]*|0) limit=12 ;; esac
    TS_MEMO_DIR=$(tmpdir 2>/dev/null) || { TS_MEMO_DIR=""; return 0; }
    while IFS=$'\t' read -r num head base; do
        [ -n "$num" ] || continue
        case "$bases" in *$'\n'"$base"$'\n'*) continue ;; esac
        bases="$bases"$'\n'"$base"$'\n'
        ts_required_set "$base" >/dev/null 2>&1
    done <<<"$rows"
    while IFS=$'\t' read -r num head base; do
        [ -n "$num" ] || continue
        { ts_pr_class "$num" "$head" "$base"; ts_unresolved_threads "$num"; } >/dev/null 2>&1 &
        running=$((running + 1))
        if [ "$running" -ge "$limit" ]; then wait; running=0; fi
    done <<<"$rows"
    wait
}

_ts_required_set_live() {
    local rules classic line
    declare -F ghq_scan_gate >/dev/null 2>&1 || . "$_TS_LIB_DIR/gh-quota.sh"
    if ! line=$(HIMMEL_QUOTA_DIR="${HIMMEL_QUOTA_DIR:-$(ts_state_dir)/quota}" ghq_scan_gate main core ticket-status); then
        printf '%s\n' "$line" >&2
        return 1
    fi
    rules=$(_ts_gh api "repos/{owner}/{repo}/rules/branches/$1" 2>/dev/null) || return 1
    rules=$(jq -r '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]? | "\(.context)\t\(.integration_id // "")"' <<<"$rules" 2>/dev/null) || return 1
    if classic=$(gh api "repos/{owner}/{repo}/branches/$1/protection/required_status_checks" 2>&1); then
        classic=$(jq -r '((.contexts // [])[] | "\(.)\t"), ((.checks // [])[]? | "\(.context)\t\(.app_id // "")")' <<<"$classic" 2>/dev/null) || return 1
    else
        case "$classic" in *"(HTTP 404)"*) classic="" ;; *) return 1 ;; esac
    fi
    printf '%s\n%s\n' "$rules" "$classic" | sed '/^$/d' | sort -u | _required_normalize
}

_ts_repo_key() {
    local u="${GH_REPO:-}" r o h rest scp=1
    [ -n "$u" ] || u=$(git remote get-url origin 2>/dev/null) || return 1
    u="${u%/}"; u="${u%.git}"
    case "$u" in *://*) u="${u#*://}"; scp=0 ;; esac
    case "${u%%/*}" in *@*) u="${u#*@}" ;; esac
    [ "$scp" -eq 0 ] || u="${u/:/\/}"
    r="${u##*/}"; rest="${u%/*}"
    [ "$rest" != "$u" ] || return 1
    o="${rest##*/}"
    if [ "$o" != "$rest" ]; then h="${rest%/*}"; h="${h##*/}"; h="${h%%:*}"; else h="${GH_HOST:-github.com}"; fi
    [ -n "$h" ] && [ -n "$o" ] && [ -n "$r" ] || return 1
    printf '%s@%s@%s' "$h" "$o" "$r"
}

_ts_snap_required_set() {
    local f="$TS_SNAPSHOT_DIR/req-${1//\//_}" ttl="${TICKET_STATUS_REQSET_TTL:-300}" kept at now repo
    case "$ttl" in ''|*[!0-9]*) ttl=300 ;; esac
    if repo=$(_ts_repo_key); then kept="$(ts_state_dir)/required-set/$repo@${1//\//_}"; else kept=""; ttl=0; fi
    now=$(date +%s)
    if [ ! -e "$f" ] && [ ! -e "$f.fail" ]; then
        at=""
        [ "$ttl" -le 0 ] || [ ! -s "$kept" ] || { IFS= read -r at <"$kept"; }  # read-sink-ok: our own state file, a bare epoch
        case "$at" in ''|*[!0-9]*) at="" ;; esac
        if [ -n "$at" ] && [ $((now - at)) -ge 0 ] && [ $((now - at)) -lt "$ttl" ]; then
            tail -n +2 "$kept" >"$f"
        elif ts_required_set "$1" >"$f.t" 2>/dev/null; then
            mv "$f.t" "$f"
            if [ "$ttl" -gt 0 ] && mkdir -p "${kept%/*}" 2>/dev/null; then
                { printf '%s\n' "$now"; cat "$f"; } >"$kept.$$" && mv "$kept.$$" "$kept"  # read-sink-ok: our own snapshot file
            fi
        else rm -f "$f.t"; : >"$f.fail"; fi
    fi
    [ -e "$f" ] || return 1
    # read-sink-ok: $f is under the sweep's own snapshot dir, built from a base ref name, never from argv or a record
    cat "$f"
}

_ts_pr_class_live() {
    local reqs out rows prows="" st
    if [ -n "${TS_SNAPSHOT_DIR:-}" ]; then
        reqs=$(_ts_snap_required_set "$3") || { echo "!required-set"; return 1; }
        [ -e "$TS_SNAPSHOT_DIR/rows-$1.tsv" ] || { echo "!gh"; return 1; }
        rows=$(cat "$TS_SNAPSHOT_DIR/rows-$1.tsv")
        prows=$(cat "$TS_SNAPSHOT_DIR/prows-$1.tsv" 2>/dev/null)
    else
        reqs=$(ts_required_set "$3") || { echo "!required-set"; return 1; }
        out=$(GH_READ_QUIET=1 _ts_gh pr checks "$1" --json bucket,name 2>&1)
        if rows=$(jq -r '.[] | "\(.bucket)\t\(.name)"' <<<"$out" 2>/dev/null); then
            :
        else
            case "$out" in *"no checks reported"*) rows="" ;; *) echo "!gh"; return 1 ;; esac
        fi
    fi
    if [ -z "$reqs" ]; then
        if [ -z "$rows" ]; then echo none
        elif grep -q '^pending' <<<"$rows"; then echo pending
        else echo green
        fi
        return 0
    fi
    if [ -z "${TS_SNAPSHOT_DIR:-}" ] && _has_producer_ids "$reqs"; then
        out=$(_ts_gh api "repos/{owner}/{repo}/commits/$2/check-runs?per_page=100" --paginate 2>/dev/null) || { echo "!gh"; return 1; }
        prows=$(jq -r '.check_runs[] | if .id == null then error("check-run with no id") else "\(if .status != "completed" then "pending" elif (.conclusion == "success" or .conclusion == "neutral" or .conclusion == "skipped") then "pass" elif .conclusion == "cancelled" then "cancel" else "fail" end)\t\(.name)\t\(.app.id // "")\t\(.started_at // "")\t\(.id)" end' <<<"$out" 2>/dev/null) || { echo "!gh"; return 1; }
    fi
    st=$(_required_status "$reqs" "$rows" "$prows")
    if grep -q '^fail' <<<"$st"; then echo red; return 0; fi
    if ! grep -qv '^missing' <<<"$st"; then echo none; return 0; fi
    if grep -q '^missing\|^pending' <<<"$st"; then echo pending; return 0; fi
    if awk -F'\t' 'NR == FNR { if ($2 == "") n[$1] = 1; next } $1 == "pending" && ($2 in n) { f = 1 } END { exit !f }' \
        <(printf '%s\n' "$reqs") <(printf '%s\n' "$rows"); then
        echo pending
    else
        echo green
    fi
}

_ts_unresolved_threads_live() {
    local out n
    if [ -n "${TS_SNAPSHOT_DIR:-}" ]; then
        awk -F'\t' -v n="$1" '$1 == n { print $2; f = 1; exit } END { exit !f }' "$TS_SNAPSHOT_DIR/threads.tsv" 2>/dev/null
        return
    fi
    # shellcheck disable=SC2016  # $owner/$name/$number are GraphQL variables
    out=$(_ts_gh api graphql -F owner='{owner}' -F name='{repo}' -F number="$1" \
        -f query='query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved}}}}}' 2>/dev/null) || return 1
    n=$(jq -r '.data.repository.pullRequest.reviewThreads
        | if .pageInfo.hasNextPage != false then error("more threads") else .nodes | map(select(.isResolved | not)) | length end' <<<"$out" 2>/dev/null) || return 1
    case "$n" in ''|*[!0-9]*) return 1 ;; esac
    echo "$n"
}

ts_record_path() { printf '%s/workers/%s.json' "$(ts_state_dir)" "$1"; }

ts_record_read() {
    local p
    p=$(ts_record_path "$1")
    TS_REC='{}'
    [ -e "$p" ] || return 0
    TS_REC=$(jq -ce 'if type == "object" then . else error("not an object") end' 2>/dev/null < "$p") || { TS_REC='{}'; return 1; }
}

ts_record_write() {
    local p
    p=$(ts_record_path "$1")
    mkdir -p "${p%/*}" 2>/dev/null || return 1
    printf '%s\n' "$2" | atomic_write "$p" 2>/dev/null
}

ts_marker_newest() {
    local line newest="" bullets rc dir=.
    local succession_re='^- [0-9]{1,2}:[0-9]{2} SUCCESSION([^A-Za-z0-9-]|$)'
    case "$1" in */*) dir=${1%/*}; [ -n "$dir" ] || dir=/ ;; esac
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then
        while [ ! -e "$dir" ] && [ ! -L "$dir" ]; do
            case "$dir" in */?*) dir=${dir%/*}; [ -n "$dir" ] || dir=/ ;; *) dir=. ;; esac
        done
        if [ -d "$dir" ] && [ -x "$dir" ]; then return 2; fi
    fi
    [ -f "$1" ] && [ -r "$1" ] || return 1
    [ "$(tr -d '\000' < "$1" | wc -c)" -eq "$(wc -c < "$1")" ] 2>/dev/null || return 1 # read-sink-ok: $1 is a worker handover doc path (the worker record, --doc, or status-drift's <key>-N*.md scan under --docs-dir or the handover root), only byte counts come out
    bullets=$(grep -a '^-' -- "$1" 2>/dev/null) && rc=0 || rc=$? # read-sink-ok: $1 is a worker handover doc path (the worker record, --doc, or status-drift's <key>-N*.md scan under --docs-dir or the handover root), bullet lines only, only a marker word comes out
    [ "$rc" -le 1 ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        if status_marker_parse "$line" >/dev/null; then
            newest=${BASH_REMATCH[3]}
            if status_marker_is_parked "$newest"; then newest=PARKED-USAGE; fi
        elif [[ "$line" =~ $succession_re ]]; then
            case "$newest" in WRAPPED|HALTED) ;; *) newest=SUCCESSION ;; esac
        fi
    done <<<"$bullets"
    printf '%s\n' "$newest"
}

_ts_epoch_of_iso() {
    date -u -d "$1" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$1" +%s 2>/dev/null
}

ts_now() {
    case "${TICKET_STATUS_NOW:-}" in
        ''|*[!0-9]*) date -u +%s ;;
        *) printf '%s\n' "$TICKET_STATUS_NOW" ;;
    esac
}

_ts_date_ok() {
    local e
    [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
    e=$(date -u -d "$1" +%s 2>/dev/null || date -u -j -f %Y-%m-%d "$1" +%s 2>/dev/null) || return 1 # swallow-ok: the BSD form follows
    [ "$(date -u -d "@$e" +%Y-%m-%d 2>/dev/null || date -u -r "$e" +%Y-%m-%d 2>/dev/null)" = "$1" ] # swallow-ok: the BSD form follows
}

_ts_await_secs() {
    local v n
    TS_AWAIT_SECS=$2
    v="${!1:-}"
    [ -n "$v" ] || return 0
    if [[ "$v" =~ ^[1-9][0-9]{0,3}[hd]$ ]]; then
        n=${v%[hd]}
        case "$v" in *h) n=$((n * 3600)) ;; *) n=$((n * 86400)) ;; esac
        if [ "$n" -le "$3" ]; then TS_AWAIT_SECS=$n; return 0; fi
    fi
    return 1
}

ts_await_env_bad() {
    _ts_await_secs TICKET_STATUS_AWAIT_MAX 1209600 1209600 || echo TICKET_STATUS_AWAIT_MAX
    _ts_await_secs TICKET_STATUS_AWAIT_TTL_CHIEF 86400 1000000000 || echo TICKET_STATUS_AWAIT_TTL_CHIEF
    _ts_await_secs TICKET_STATUS_AWAIT_TTL_OPERATOR 259200 1000000000 || echo TICKET_STATUS_AWAIT_TTL_OPERATOR
    _ts_await_secs TICKET_STATUS_AWAIT_TTL_OTHER 259200 1000000000 || echo TICKET_STATUS_AWAIT_TTL_OTHER
    _ts_await_secs TICKET_STATUS_AWAIT_TTL_RESUME 21600 1000000000 || echo TICKET_STATUS_AWAIT_TTL_RESUME
    return 0
}

ts_await_due() {
    local since=$1 who=$2 day=${3:-} se due max ttl
    se=$(_ts_epoch_of_iso "$since") || return 1
    _ts_await_secs TICKET_STATUS_AWAIT_MAX 1209600 1209600; max=$TS_AWAIT_SECS
    case "$who" in
        chief) _ts_await_secs TICKET_STATUS_AWAIT_TTL_CHIEF 86400 1000000000 ;;
        resume) _ts_await_secs TICKET_STATUS_AWAIT_TTL_RESUME 21600 1000000000 ;;
        operator) _ts_await_secs TICKET_STATUS_AWAIT_TTL_OPERATOR 259200 1000000000 ;;
        *) _ts_await_secs TICKET_STATUS_AWAIT_TTL_OTHER 259200 1000000000 ;;
    esac
    ttl=$TS_AWAIT_SECS
    if [ -n "$day" ]; then
        _ts_date_ok "$day" || return 1
        due=$(TZ=UTC LC_ALL=C _ts_epoch_of_iso "${day}T23:59:59Z") || return 1
    else
        due=$((se + ttl))
    fi
    [ "$due" -le $((se + max)) ] || due=$((se + max))
    TZ=UTC LC_ALL=C date -u -d "@$due" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || TZ=UTC LC_ALL=C date -u -r "$due" +%Y-%m-%dT%H:%M:%SZ # swallow-ok: the BSD form follows
}

ts_worker_state() {
    local cached=""
    if [ -n "${TS_STATE_CACHE_FILE:-}" ] && [ -z "${2:-}" ]; then
        cached=$(TS_C_DOC=$1 awk -F'\t' '$1 == ENVIRON["TS_C_DOC"] { s = $2 } END { print s }' "$TS_STATE_CACHE_FILE" 2>/dev/null)
        if [ -n "$cached" ]; then printf '%s\n' "$cached"; return 0; fi
    fi
    _ts_worker_state "$1" ${2+"$2"}
    echo "$TS_WORKER_STATE"
    if [ -n "${TS_STATE_CACHE_FILE:-}" ] && [ -z "${2:-}" ]; then printf '%s\t%s\n' "$1" "$TS_WORKER_STATE" >> "$TS_STATE_CACHE_FILE" 2>/dev/null; fi
    return 0
}

ts_worker_ownership() {
    _ts_worker_state "$1" ${2+"$2"}
    if [ "$TS_ABANDONED" = yes ]; then echo abandoned; else echo "$TS_WORKER_STATE"; fi
}

ts_preload_dispositions() {
    local out
    TS_DISP_FILE=""
    out=$(python3 -I -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from fleet_runtime import WorkerStates
states = WorkerStates()
valid = ("pending", "committed", "unknown", "launched", "refused", "complete", "legacy")
for doc in sys.stdin.read().split("\n"):
    if not doc or "\t" in doc:
        continue
    phase = states.batched(doc)
    if phase in valid:
        print(doc + "\t" + json.dumps(phase))
' "$_TS_LIB_DIR" 2>/dev/null) || return 0
    [ -n "$out" ] || return 0
    TS_DISP_FILE=$(mktemp -t ts-disp.XXXXXX) || { TS_DISP_FILE=""; return 0; }
    printf '%s\n' "$out" > "$TS_DISP_FILE"
}

ts_preload_live_sessions() {
    local p comm st kv docs=""
    TS_LIVE_DOCS="" TS_LIVE_DOCS_LOADED=""
    [ -d /proc/self ] || return 0
    for p in /proc/[0-9]*; do
        IFS= read -r comm 2>/dev/null < "$p/comm" || { [ ! -d "$p" ] || return 0; continue; }
        [ "$comm" = claude ] || continue
        IFS= read -r st 2>/dev/null < "$p/stat" || { [ ! -d "$p" ] || return 0; continue; }
        st=${st##*) }
        case "${st%% *}" in Z|X) continue ;; esac
        { while IFS= read -r -d '' kv; do
            case "$kv" in WORKER_SESSION_DOC=*) docs="$docs${kv#WORKER_SESSION_DOC=}"$'\n' ;; esac
        done; } 2>/dev/null < "$p/environ" || { [ ! -d "$p" ] || return 0; }
    done
    TS_LIVE_DOCS=$'\n'"$docs"
    TS_LIVE_DOCS_LOADED=yes
}

_ts_no_live_session_on() {
    local dir resolved p comm st kv
    [ -d /proc/self ] || return 1
    if [ "${TS_LIVE_DOCS_LOADED:-}" = yes ]; then
        case "$TS_LIVE_DOCS" in *$'\n'"$1"$'\n'*) return 1 ;; esac
    fi
    dir=$(cd -P -- "$(dirname -- "$1")" 2>/dev/null && pwd -P) && resolved="$dir/${1##*/}" || resolved=$1
    if [ "${TS_LIVE_DOCS_LOADED:-}" = yes ]; then
        case "$TS_LIVE_DOCS" in *$'\n'"$resolved"$'\n'*) return 1 ;; esac
    fi
    for p in /proc/[0-9]*; do
        IFS= read -r comm 2>/dev/null < "$p/comm" || { [ ! -d "$p" ] || return 1; continue; }
        [ "$comm" = claude ] || continue
        IFS= read -r st 2>/dev/null < "$p/stat" || { [ ! -d "$p" ] || return 1; continue; }
        st=${st##*) }
        case "${st%% *}" in Z|X) continue ;; esac
        { while IFS= read -r -d '' kv; do
            case "$kv" in "WORKER_SESSION_DOC=$1"|"WORKER_SESSION_DOC=$resolved") return 1 ;; esac
        done; } 2>/dev/null < "$p/environ" || { [ ! -d "$p" ] || return 1; }
    done
    return 0
}

_ts_derive_worker_state() {
    _ts_worker_state "$1"
    [ "$TS_DOC_GONE" != yes ] || TS_WORKER_STATE=wrapped
}

_ts_worker_state() {
    local marker out rc hb hb_epoch age=0 warn
    TS_LOCK_HELD="" TS_LOCK_DEAD="" TS_OPEN_EVIDENCE="" TS_ABANDONED="" TS_DOC_GONE=""
    [ -n "$1" ] || { TS_WORKER_STATE=unknown; return 0; }
    local attempt_protected terminal="" marker_unread="" doc_absent="" preloaded=""
    if [ -z "${2:-}" ] && [ -n "${TS_DISP_FILE:-}" ]; then
        preloaded=$(TS_DISP_DOC=$1 awk -F'\t' '$1 == ENVIRON["TS_DISP_DOC"] { print $2; exit }' "$TS_DISP_FILE" 2>/dev/null)
    fi
    case "${2:-$preloaded}" in
        '"pending"'|'"committed"'|'"unknown"'|'"launched"'|'"refused"'|'"complete"'|'"legacy"') attempt_protected=${2:-$preloaded} ;;
        *) attempt_protected=$(python3 -I "$_TS_LIB_DIR/fleet_runtime.py" disposition --doc="$1") || attempt_protected='"unknown"' ;;
    esac
    case "$attempt_protected" in
        '"pending"'|'"committed"'|'"unknown"') TS_WORKER_STATE=unknown; return 0 ;;
        '"launched"') TS_OPEN_EVIDENCE=yes ;;
        '"refused"'|'"complete"') terminal=yes ;;
    esac
    marker=$(ts_marker_newest "$1") && rc=0 || rc=$?
    case "$rc" in 0) ;; 2) doc_absent=yes ;; *) marker_unread=yes ;; esac
    case "$marker" in WRAPPED|HALTED) TS_WORKER_STATE=wrapped; return 0 ;; esac
    [ -z "$marker$marker_unread" ] || TS_OPEN_EVIDENCE=yes
    if [ -n "${TICKET_STATUS_QUEUE_LOCK:-}" ]; then
        out=$("$TICKET_STATUS_QUEUE_LOCK" status "$1" 2>/dev/null); rc=$?
    else
        out=$(bash "$_TS_LIB_DIR/../handover/queue-lock.sh" status "$1" 2>/dev/null); rc=$?
    fi
    case "$rc" in
        11|12) TS_LOCK_HELD=yes ;;
        0) TS_LOCK_HELD=no ;;
        *) TS_WORKER_STATE=unknown; return 0 ;;
    esac
    if [ "$rc" -eq 12 ]; then
        if grep -q '^status: STALE-DEAD' <<<"$out"; then TS_LOCK_DEAD=yes; else TS_LOCK_DEAD=no; fi
    fi
    if [ -n "$doc_absent" ] && [ "$TS_LOCK_HELD" = no ] && [ "$attempt_protected" != '"launched"' ]; then TS_DOC_GONE=yes; fi
    if [ -n "$terminal" ] && [ "$TS_LOCK_HELD" = no ] && [ -z "$marker" ] && [ -z "$marker_unread" ]; then TS_WORKER_STATE=wrapped; return 0; fi
    if status_marker_is_parked "$marker"; then TS_WORKER_STATE=parked; return 0; fi
    if [ "$TS_LOCK_HELD" = no ]; then
        if [ -n "$marker" ] && [ "$attempt_protected" != '"launched"' ] && _ts_no_live_session_on "$1"; then
            TS_OPEN_EVIDENCE="" TS_ABANDONED=yes
        fi
        TS_WORKER_STATE=unknown; return 0
    fi
    hb=$(printf '%s\n' "$out" | sed -n 's/.*"heartbeat"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
    if [ -n "$hb" ] && hb_epoch=$(_ts_epoch_of_iso "$hb"); then
        age=$(( $(date -u +%s) - hb_epoch ))
    fi
    warn="${QUEUE_LOCK_IDLE_WARN_SECONDS:-2700}"
    case "$warn" in ''|*[!0-9]*) warn=2700 ;; esac
    if [ "$rc" -eq 12 ] || [ "$age" -ge "$warn" ]; then TS_WORKER_STATE=IDLE-HELD; return 0; fi
    case "$marker" in
        READY|BLOCKED) TS_WORKER_STATE=idle ;;
        LIVE|FINDING|RESOLVED|RESUMED|SUCCESSION) TS_WORKER_STATE=live ;;
        *) TS_WORKER_STATE=unknown ;;
    esac
}

ts_merge_rows() {
    GH_READ_NO_MAIN_FALLBACK=1 python3 -I "$_TS_LIB_DIR/merge-rows-effective.py" "$@"
}

ts_owner_rows() {
    jq -Rrs 'def ok($re): if type == "string" and test($re) then . else "" end;
        def tsre: "\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z";
        def whore: "\\A(chief|operator|[a-z][a-z0-9-]{0,31})\\z";
        def datere: "\\A[0-9]{4}-[0-9]{2}-[0-9]{2}\\z";
        [split("\n")[] | fromjson? | select(type == "object" and (.key | type) == "string" and (.key | test("^[A-Za-z][A-Za-z0-9]*-[0-9]+$")))] as $all
        | ($all[] | select((.event == "hold" or .event == "hold-release") and .result == "moved")
            | ["hold", .key, .event, (.ts | ok(tsre)), (.owner | ok(whore)), (.until | ok(datere)),
                ((.reason // "") | if type == "string" then gsub("[|\t\r\n\u001f]"; "") else "" end)] | join("\u001f")),
          ([$all[] | select(.event == "merge" and has("contract") and .contract != "")] | group_by(.key)[] | select(last.contract == "no") | last as $l
            | ["merge", .[0].key, ($l.remainder | ok("\\A[a-z-]{1,20}\\z")), (if $l.remainder == "owed" then ($l.owed | ok(whore)) else "" end),
                ($l.owed_due | ok(datere)), ($l.ts | ok(tsre))] | join("\u001f")),
          ([$all[] | select((.ts | type) == "string")] | group_by(.key)[] | . as $g
            | ([range(0; length) | select($g[.] | (.event == "merge" and has("contract") and .contract != "") or (.result == "moved" and .event != "hold" and .event != "hold-release") or (.event == "live" and .result != "skip" and .result != "disabled"))] | last // 0) as $a
            | ("D6n", "D5c") as $r
            | ([$g[$a:][] | select(.rule == $r)] | first) as $f
            | select($f != null)
            | ["park", $g[0].key, $r, ($f.ts | ok(tsre))] | join("\u001f"))' 2>/dev/null # swallow-ok: unreadable rows are no rows, so no wait is named
}

ts_park_since_rows() {
    ts_merge_rows "$1" 2>/dev/null | ts_owner_rows | awk -F'\037' '$1 == "park" && $4 != "" { print $2 "\t" $3 "\t" $4 }' # swallow-ok: an unreadable log has no park start
}

ts_owner() {
    local key=$1 rows hold merge log tw who since due src what
    local h_ev="" h_since="" h_who="" h_until="" h_reason="" m_rem="" o_who="" o_due="" o_ts="" p_rule="" p_src="" p_since=""
    local h_sec=-1 o_sec=-1 p_sec=-1
    TS_OWNER_ANS=none TS_OWNER_HOLD_VALID=""
    case "${TS_WORKER_STATE:-none}" in
        none|wrapped) ;;
        IDLE-HELD|parked)
            if [ "${TS_LOCK_DEAD:-}" != yes ]; then
                TS_OWNER_ANS=$(printf 'worker\t%s' "$TS_WORKER_STATE"); printf '%s\n' "$TS_OWNER_ANS"; return 0
            fi ;;
        *) TS_OWNER_ANS=$(printf 'worker\t%s' "$TS_WORKER_STATE"); printf '%s\n' "$TS_OWNER_ANS"; return 0 ;;
    esac
    if [ -n "${TS_OWNER_ROWS:-}" ]; then
        rows=$(awk -F'\037' -v k="$key" '$2 == k' "$TS_OWNER_ROWS" 2>/dev/null) # swallow-ok: an unreadable rows file names no wait
    else
        rows=""
        log="$(ts_state_dir)/status-events.jsonl"
        if [ -r "$log" ]; then rows=$(ts_merge_rows "$log" 2>/dev/null | ts_owner_rows | awk -F'\037' -v k="$key" '$2 == k'); fi
    fi
    if [ "${TS_OWNER_HELD:-no}" = yes ]; then
        TS_OWNER_HOLD_VALID=no
        hold=$(awk -F'\037' '$1 == "hold" { l = $0 } END { if (l != "") print l }' <<<"$rows")
        if [ -n "$hold" ]; then
            IFS=$'\037' read -r _ _ h_ev h_since h_who h_until h_reason <<<"$hold"
            if [ "$h_ev" = hold ] && [ -n "$h_who" ] && [ -n "$h_since" ] && h_sec=$(_ts_epoch_of_iso "$h_since"); then
                TS_OWNER_HOLD_VALID=yes
                _ts_date_ok "$h_until" || h_until=""
            else
                h_sec=-1
            fi
        fi
    fi
    merge=$(awk -F'\037' '$1 == "merge" { l = $0 } END { if (l != "") print l }' <<<"$rows")
    if [ -n "$merge" ]; then
        IFS=$'\037' read -r _ _ m_rem o_who o_due o_ts <<<"$merge"
        if [ "$m_rem" = owed ] && [ -n "$o_who" ] && [ -n "$o_ts" ] && _ts_date_ok "$o_due" \
            && o_sec=$(_ts_epoch_of_iso "$o_ts") && _ts_epoch_of_iso "${o_due}T23:59:59Z" >/dev/null; then
            :
        else
            o_sec=-1
        fi
    fi
    case "${TS_RULE:-}" in
        D6n) p_rule=D6n p_src=d6n ;;
        D5c) [ "$m_rem" != remaining ] || { p_rule=D5c; p_src=resume; } ;;
    esac
    if [ -n "$p_rule" ]; then
        p_since=$(awk -F'\037' -v r="$p_rule" '$1 == "park" && $3 == r { print $4; exit }' <<<"$rows")
        if [[ "$p_since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && p_sec=$(_ts_epoch_of_iso "$p_since"); then
            :
        else
            p_sec=-1
        fi
    fi
    if [ "$h_sec" -ge 0 ] && [ "$h_sec" -ge "$o_sec" ] && [ "$h_sec" -ge "$p_sec" ]; then
        who=$h_who since=$h_since src=hold what=$h_reason
        tw=$who; [ "$tw" != resume ] || tw=other
        due=$(ts_await_due "$since" "$tw" "$h_until") || due=""
    elif [ "$o_sec" -ge 0 ] && [ "$o_sec" -ge "$p_sec" ]; then
        who=$o_who since=$o_ts src=owed what="the partial merge left a step owed by $o_who"
        tw=$who; [ "$tw" != resume ] || tw=other
        due=$(ts_await_due "$since" "$tw" "$o_due") || due=""
    elif [ "$p_sec" -ge 0 ]; then
        who=chief since=$p_since src=$p_src
        if [ "$src" = d6n ]; then
            what="the worker wrapped and the brief says Completes ticket: no, so the chief decides the remainder"
            due=$(ts_await_due "$since" chief) || due=""
        else
            what="the partial merge left a remainder for a RESUME worker"
            due=$(ts_await_due "$since" resume) || due=""
        fi
    else
        printf '%s\n' "$TS_OWNER_ANS"
        return 0
    fi
    if [ -z "$due" ]; then
        printf '%s\n' "$TS_OWNER_ANS"
        return 0
    fi
    what=$(printf '%s' "$what" | tr -d '|\t\r\n')
    TS_OWNER_ANS=$(printf 'awaiting\t%s\t%s\t%s\t%s\t%s' "$who" "$since" "$due" "$src" "$what")
    printf '%s\n' "$TS_OWNER_ANS"
}

ts_partial_merge() {
    local log rc=0
    log="$(ts_state_dir)/status-events.jsonl"
    [ -r "$log" ] || return 1
    _ts_merge_last "$log" "$1" || rc=$?
    [ "$rc" -ne 2 ] || return 2
    [ "$rc" -eq 0 ] && [ "$TS_ML_CONTRACT" = no ]
}

_TS_MI="" _TS_MI_SIG=""
_ts_merge_last() {
    local sig line rows
    TS_ML_CONTRACT="" TS_ML_RESULT="" TS_ML_PR="" TS_ML_REPO="" TS_ML_OWED="" TS_ML_OWED_DUE=""
    sig="$1|$_TS_LIB_DIR|$(stat -c '%s:%y:%i' "$1" 2>/dev/null || stat -f '%z:%m:%i' "$1" 2>/dev/null)" # gnu-ok: the BSD form follows; size, mtime and inode, so a replaced log of the same size is read again (GNU stat gives the mtime to the nanosecond, BSD stat to the second: there a same-size rewrite in place inside one second is not seen)
    if [ "$_TS_MI_SIG" != "$sig" ]; then
        _TS_MI_SIG=""
        rows=$(ts_merge_rows "$1" 2>/dev/null) || return 2
        _TS_MI=$(jq -R -r 'fromjson? | select(type == "object" and .event == "merge" and has("contract")) | [.key, .contract, (.result // ""), (.pr // "" | tostring), (.repo // ""), (if .remainder == "owed" then (.owed // "" | tostring) else "" end), (if .remainder == "owed" then (.owed_due // "" | tostring) else "" end)] | @tsv' <<<"$rows" 2>/dev/null) || return 2
        _TS_MI_SIG=$sig
    fi
    line=$(awk -F'\t' -v k="$2" '$1 == k { l = $0 } END { if (l != "") print l }' <<<"$_TS_MI")
    [ -n "$line" ] || return 1
    TS_ML_CONTRACT=$(cut -f2 <<<"$line")
    TS_ML_RESULT=$(cut -f3 <<<"$line")
    TS_ML_PR=$(cut -f4 <<<"$line")
    TS_ML_REPO=$(cut -f5 <<<"$line")
    TS_ML_OWED=$(cut -f6 <<<"$line")
    TS_ML_OWED_DUE=$(cut -f7 <<<"$line")
}

ts_has_merge_row() {
    local log rc=0
    log="$(ts_state_dir)/status-events.jsonl"
    [ -r "$log" ] || return 1
    _ts_merge_last "$log" "$1" || rc=$?
    return "$rc"
}

ts_merged_no_row() {
    local log json rows num title k
    TS_MERGED_PR=""
    log="$(ts_state_dir)/status-events.jsonl"
    if [ -r "$log" ]; then
        num=$(jq -Rr --arg k "$1" 'fromjson? | select(.key == $k and .stage == "merged-no-row") | .merged_pr // empty' "$log" 2>/dev/null | tail -n 1)
        case "$num" in ''|*[!0-9]*) ;; *) TS_MERGED_PR=$num; return 0 ;; esac
    fi
    [ -z "${TS_SNAPSHOT_DIR:-}" ] || return 1
    json=$(_ts_gh pr list --state merged --search "$1 in:title" --limit "${TICKET_STATUS_PR_LIMIT:-50}" \
        --json number,title 2>/dev/null) || return 2
    rows=$(jq -r 'sort_by(.number) | reverse | .[] | [.number, .title] | @tsv' <<<"$json" 2>/dev/null) || return 2
    while IFS=$'\t' read -r num title; do
        [ -n "$num" ] || continue
        k=$(ticket_key_from_title "$title") || continue
        [ "$k" = "$1" ] || continue
        TS_MERGED_PR=$num
        return 0
    done <<<"$rows"
    return 1
}

ts_done_pending() {
    local log rc=0
    log="$(ts_state_dir)/status-events.jsonl"
    [ -e "$log" ] || return 1
    [ -r "$log" ] || return 2
    _ts_merge_last "$log" "$1" || rc=$?
    [ "$rc" -ne 2 ] || return 2
    [ "$rc" -eq 0 ] && [ "$TS_ML_CONTRACT" = yes ] && [ "$TS_ML_RESULT" != moved ] && [ "$TS_ML_RESULT" != noop ]
}

_ts_no_write() { TS_DERIVED="no-write"; TS_RESULT="$1"; TS_RULE="$2"; TS_STAGE="${3:-}"; }

_ts_remainder_owner() {
    local keys
    keys=$(printf '%s\n' "$2" | grep -oE '([Oo]wner:[[:space:]]*|→[[:space:]]*|->[[:space:]]*)[A-Z][A-Z0-9]*-[0-9]+([^[:alnum:]-]|$)' | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | grep -vxF "$1" | sort -u | paste -sd, - | sed 's/,/, /g') || keys=""  # swallow-ok: no key in the text is the empty answer
    if [ -n "$keys" ]; then printf '%s' "$keys"; return 0; fi
    if grep -qiE 'chief[ -](step|run)' <<<"$2"; then printf 'chief step'; return 0; fi
    return 1
}

ts_owed_lines() {
    python3 -I "$_TS_LIB_DIR/pr_remainder.py" --owed-lines
}

ts_owed_chief_paths() {
    local ans owed text paths found=1
    local re='(^|[[:space:]`'"'"'"(,;[])(\.\.?/)*(([A-Za-z0-9_][A-Za-z0-9_.-]*/)*[A-Za-z0-9_][A-Za-z0-9_.-]*\.(sh|bash|py|mjs|cjs|js|ts|tsx|json|jsonl|tsv|yml|yaml|md|toml)|([A-Za-z0-9_][A-Za-z0-9_.-]*/){2,})([[:space:]`'"'"'"),;:.]|$)'
    [ -f "$1" ] || return 3
    ans=$(tr -d '\r' | python3 -I "$1" --units "$2" 2>/dev/null) || return 3
    owed=${ans##*$'\t'}
    case "$owed" in chief-owed=*) owed=${owed#chief-owed=} ;; *) return 3 ;; esac
    while IFS= read -r text; do
        [ -n "$text" ] || continue
        paths=$(printf '%s\n' "$text" | grep -oE "$re" | sed -E 's/^[^A-Za-z0-9_./]//; s/[^A-Za-z0-9_/]$//' | sort -u | paste -sd, - | sed 's/,/, /g') || paths=""  # swallow-ok: no path in the line is the empty answer
        [ -n "$paths" ] || continue
        printf '%s\t%s\n' "$paths" "$text"
        found=0
    done <<<"${owed//¦/$'\n'}"
    return "$found"
}

ts_owed_chief_steps() {
    local body paths invalid rc=0
    body=$(cat) || return 3
    paths=$(printf '%s' "$body" | ts_owed_chief_paths "$1" "$2") || rc=$?
    case "$rc" in 0) printf '%s\n' "$paths"; return 0 ;; 3) return 3 ;; esac
    invalid=$(printf '%s' "$body" | python3 -I "$1" --chief-invalid "$2" 2>/dev/null) || return 3
    [ -n "$invalid" ] || return 1
    printf '%s\n' "$invalid"
}

ts_preload_d5d() {
    local log
    TS_D5D_FILE=""
    log="$(ts_state_dir)/status-events.jsonl"
    [ -r "$log" ] || return 0
    TS_D5D_FILE=$(mktemp -t ts-d5d.XXXXXX) || { TS_D5D_FILE=""; return 0; }
    if ! jq -Rr 'fromjson? | select(.rule == "D5d" and (.key | type) == "string" and (.merged_pr | type) == "string") | (.owner // empty) as $o | [.key, .merged_pr, ($o | tostring)] | @tsv' "$log" > "$TS_D5D_FILE" 2>/dev/null; then
        rm -f "$TS_D5D_FILE"
        TS_D5D_FILE=""
    fi
}

_ts_d5d() {
    local key=$1 mpr=$2 repo=${3:-} owho=${4:-} odue=${5:-} log body ans kind rest owner
    TS_D5D_OWNER=""
    case "$mpr" in ''|*[!0-9]*) return 1 ;; esac
    log="$(ts_state_dir)/status-events.jsonl"
    owner=""
    if [ -n "${TS_D5D_FILE:-}" ]; then
        owner=$(TS_D5D_KEY=$key TS_D5D_PR=$mpr awk -F'\t' '$1 == ENVIRON["TS_D5D_KEY"] && $2 == ENVIRON["TS_D5D_PR"] { o = $3 } END { print o }' "$TS_D5D_FILE" 2>/dev/null)
    elif [ -r "$log" ]; then
        owner=$(jq -Rr --arg k "$key" --arg p "$mpr" 'fromjson? | select(.key == $k and .rule == "D5d" and .merged_pr == $p) | .owner // empty' "$log" 2>/dev/null | tail -n 1)  # swallow-ok: an unreadable log is no logged answer
    fi
    if [ -n "$owner" ]; then TS_D5D_OWNER=$owner TS_MERGED_PR=$mpr; return 0; fi
    case "$owho" in
        chief|operator|proof) if _ts_date_ok "$odue"; then TS_D5D_OWNER="$owho by $odue" TS_MERGED_PR=$mpr; return 0; fi ;;
    esac
    [ -z "${TS_SNAPSHOT_DIR:-}" ] || return 1
    body=$(_ts_gh pr view "$mpr" ${repo:+--repo "$repo"} --json body -q .body 2>/dev/null) || return 1
    ans=$(printf '%s' "$body" | python3 -I "$_TS_LIB_DIR/pr_remainder.py" "$key" 2>/dev/null) || return 1
    kind=${ans%%$'\t'*}
    case "$kind" in
        handed-off) rest=${ans#*$'\t'}; owner=${rest%%$'\t'*} ;;
        remaining) rest=$(grep -iE '^[[:space:]]*remaining:' <<<"$body") || return 1; owner=$(_ts_remainder_owner "$key" "$rest") || return 1 ;;
        owed)
            rest=${ans#*$'\t'}; owho=${rest%%$'\t'*}; rest=${rest#*$'\t'}; odue=${rest%%$'\t'*}
            case "$owho" in chief|operator|proof) _ts_date_ok "$odue" || return 1; owner="$owho by $odue" ;; *) return 1 ;; esac ;;
        *) return 1 ;;
    esac
    [ -n "$owner" ] || return 1
    TS_D5D_OWNER=$owner TS_MERGED_PR=$mpr
}

_ts_brief_completes_no() {
    local brief=$1 flag
    [ -r "$brief" ] || brief=$(jq -r '.resume_brief // ""' <<<"$TS_REC")
    [ -n "$brief" ] && [ -r "$brief" ] || return 1
    flag=$(sed -nE '/^## Results/q; s/^> \*\*Completes ticket:\*\* (yes|no)[[:space:]]*$/\1/p' < "$brief" | sort | head -n 1)
    [ "$flag" = no ]
}

_ts_derive_d6() {
    TS_DERIVED="To Do"; TS_RULE=D6
    if [ "$TS_J_STATUS" = "In Progress" ] && _ts_brief_completes_no "$1"; then TS_RULE=D6n; fi
}

_ts_other_worker_keeps_ownership() {
    [ "$TS_WORKER_STATE" != wrapped ] || return 1
    [ "$TS_LOCK_HELD" != no ] || [ "$TS_OPEN_EVIDENCE" = yes ]
}

_ts_bucket_docs() {
    local f
    for f in "${2%/*}/$1"-N*.md; do [ -f "$f" ] && printf '%s\n' "$f"; done
    return 0
}

_ts_unrecorded_sibling_keeps_ownership() {
    [ "$TS_WORKER_STATE" != wrapped ] && [ "$TS_LOCK_HELD" != no ]
}

ts_derive() {
    local key="$1" num head base rd class latch threads s rule best=9 r doc rc other owner="" recorded=""
    TS_DERIVED=""; TS_RULE=""; TS_RESULT=""; TS_STAGE=""; TS_PR_STATE=""; TS_HEADS=""; TS_WORKER_STATE=none; TS_MERGED_PR=""; TS_D5D_OWNER=""
    TS_LOCK_HELD=""; TS_LOCK_DEAD=""; TS_LOCK_SEEN=false; TS_GONE=0; TS_OWNER_DOC=""
    ts_read_jira "$key" || { _ts_no_write miss "" get; return 0; }
    [ "$(ts_rank "$TS_J_STATUS")" -ge 0 ] || { _ts_no_write skip D0; return 0; }
    [ "$TS_J_TYPE" != Epic ] || { _ts_no_write skip D0e; return 0; }
    ts_record_read "$key" || { _ts_no_write miss "" record; return 0; }
    doc=$(jq -r '.doc // ""' <<<"$TS_REC")
    TS_LOCK_SEEN=$(jq -r '.lock_seen // false' <<<"$TS_REC")
    TS_GONE=$(jq -r '.lock_gone_sweeps // 0' <<<"$TS_REC")
    case "$TS_GONE" in ''|*[!0-9]*) TS_GONE=0 ;; esac
    if [ -n "$doc" ]; then
        _ts_derive_worker_state "$doc"
        if [ "$TS_LOCK_HELD" = yes ]; then
            TS_LOCK_SEEN=true; TS_GONE=0
        elif [ "$TS_LOCK_HELD" = no ] && [ "$TS_LOCK_SEEN" = true ]; then
            [ "${TS_EVENT:-}" != sweep ] || TS_GONE=$((TS_GONE + 1))
            [ "$TS_GONE" -lt 2 ] || TS_WORKER_STATE=wrapped
        fi
    fi
    if [ "$TS_WORKER_STATE" = wrapped ]; then
        recorded=$(jq -r '(.docs // [])[]' <<<"$TS_REC")
        while IFS= read -r other; do
            [ -n "$other" ] && [ "$other" != "$doc" ] || continue
            _ts_derive_worker_state "$other"
            _ts_other_worker_keeps_ownership || continue
            owner=$TS_WORKER_STATE; TS_OWNER_DOC=$other; break
        done <<<"$recorded"
        if [ -z "$owner" ]; then
            while IFS= read -r other; do
                [ -n "$other" ] && [ "$other" != "$doc" ] || continue
                grep -qxF -- "$other" <<<"$recorded" && continue
                _ts_derive_worker_state "$other"
                _ts_unrecorded_sibling_keeps_ownership || continue
                owner=$TS_WORKER_STATE; TS_OWNER_DOC=$other; break
            done <<<"$(_ts_bucket_docs "$key" "$doc")"
        fi
        TS_WORKER_STATE=${owner:-wrapped}
    fi
    if [ -z "${TS_SNAPSHOT_DIR:-}" ] && ! ts_scan_gate ticket-status graphql core; then _ts_no_write miss "" gh; return 0; fi
    ts_read_prs "$key" || { _ts_no_write miss "" "$TS_STAGE"; return 0; }
    if [ -n "$TS_PRS" ]; then
        while IFS=$'\t' read -r num head base rd; do
            [ -n "$num" ] || continue
            class=$(ts_pr_class "$num" "$head" "$base") || { _ts_no_write miss "" "${class#!}"; return 0; }
            threads=$(ts_unresolved_threads "$num") || { _ts_no_write miss "" gh; return 0; }
            latch=$(jq -r --arg n "$num" '.prs[$n].red_latch // false' <<<"$TS_REC")
            [ "$class" = red ] && latch=true
            [ "$class" = green ] && latch=false
            [ "$(jq -r --arg n "$num" '.prs[$n].open' <<<"$TS_REC")" != false ] || [ "$class" = red ] || latch=false
            if [ "$latch" = true ]; then s="In Progress"; rule=D1
            elif [ "$rd" = CHANGES_REQUESTED ] || [ "$threads" -gt 0 ]; then s="In Review"; rule=D2
            elif [ "$class" = pending ] || [ "$class" = green ]; then s="IN CI"; rule=D3
            else s="In Review"; rule=D4
            fi
            r=$(ts_rank "$s")
            if [ "$r" -lt "$best" ]; then best=$r; TS_DERIVED=$s; TS_RULE=$rule; fi
            TS_PR_STATE="$TS_PR_STATE$num"$'\t'"$head"$'\t'"$class"$'\t'"$latch"$'\n'
        done <<<"$TS_PRS"
        return 0
    fi
    ts_done_pending "$key"; rc=$?
    [ "$rc" -ne 0 ] || { _ts_no_write miss D4b done-pending; return 0; }
    [ "$rc" -ne 2 ] || { _ts_no_write miss "" log; return 0; }
    if [ -z "$doc" ]; then
        if [ "$TS_J_STATUS" != "IN CI" ] || ! _ts_derive_merged "$key"; then
            TS_MERGED_PR=""
            _ts_no_write skip D7
        fi
        return 0
    fi
    if [ "$TS_WORKER_STATE" != wrapped ]; then TS_DERIVED="In Progress"; TS_RULE=D5
    else _ts_derive_merged "$key" || _ts_derive_d6 "$doc"
    fi
}

_ts_derive_d5d() {
    TS_DERIVED="To Do"; TS_RULE=D5d
    case "$TS_D5D_OWNER" in "proof by "*) [ "$TS_J_STATUS" != "In Progress" ] || TS_DERIVED="In Progress" ;; esac
}

_ts_derive_merged() {
    local rc=0
    ts_partial_merge "$1" || rc=$?
    if [ "$rc" -eq 2 ]; then _ts_no_write miss "" log
    elif [ "$rc" -eq 0 ]; then
        if _ts_d5d "$1" "$TS_ML_PR" "$TS_ML_REPO" "$TS_ML_OWED" "$TS_ML_OWED_DUE"; then _ts_derive_d5d
        else TS_DERIVED="To Do"; TS_RULE=D5c
        fi
    else
        rc=0; ts_has_merge_row "$1" || rc=$?
        [ "$rc" -ne 2 ] || { _ts_no_write miss "" log; return 0; }
        [ "$rc" -eq 1 ] || return 1
        rc=0; ts_merged_no_row "$1" || rc=$?
        [ "$rc" -ne 2 ] || { _ts_no_write miss "" gh; return 0; }
        [ "$rc" -eq 0 ] || return 1
        if _ts_d5d "$1" "$TS_MERGED_PR"; then _ts_derive_d5d; TS_STAGE=merged-no-row
        else TS_DERIVED="To Do"; TS_RULE=D5c; TS_STAGE=merged-no-row
        fi
    fi
}

ts_worker_comment() {
    local key=$1 status=$2 move=$3 worker heads hash cid body out rc=1
    TS_CID=$(jq -r '.comment_id // ""' <<<"$TS_REC")
    TS_CHASH=$(jq -r '.comment_hash // ""' <<<"$TS_REC")
    worker=$(jq -r '.leg // ""' <<<"$TS_REC")
    [ -n "$worker$(jq -r '.doc // ""' <<<"$TS_REC")" ] || return 0
    heads=$(printf '%s' "$TS_PR_STATE" | awk -F'\t' 'NF { printf "%s#%s@%s", (n++ ? "," : ""), $1, substr($2, 1, 9) }')
    hash=$(printf '%s|%s|%s|%s%s' "$worker" "$TS_WORKER_STATE" "$heads" "$status" "${TS_D5D_OWNER:+|owner:$TS_D5D_OWNER}" | cksum | awk '{ print $1 }')
    [ "$hash" != "$TS_CHASH" ] || return 0
    body=$(mktemp "${TMPDIR:-/tmp}/ts-worker-comment.XXXXXX") || return 1
    printf 'WORKER %s (%s)\n\nPRs: %s\n\nJira status: %s\n\nlast move: %s\n' \
        "${worker:-?}" "$TS_WORKER_STATE" "${heads:-none}" "$status" "${move:-none}" > "$body"
    [ -z "${TS_D5D_OWNER:-}" ] || printf '\nRemainder owner: %s\n' "$TS_D5D_OWNER" >> "$body"
    if [ -n "$TS_CID" ]; then
        out=$(ts_jira comment "$key" --edit "$TS_CID" --comment-file "$body" --print-id 2>&1) && rc=0
        case "$out" in *"HTTP 404:"*) [ "$rc" -eq 0 ] || TS_CID="" ;; esac
    fi
    if [ -z "$TS_CID" ]; then
        out=$(ts_jira comment "$key" --comment-file "$body" --print-id 2>/dev/null) && rc=0
        [ "$rc" -ne 0 ] || TS_CID=$(printf '%s\n' "$out" | tail -n 1 | tr -cd '0-9')
    fi
    rm -f "$body"
    [ "$rc" -eq 0 ] && TS_CHASH=$hash
    return "$rc"
}
