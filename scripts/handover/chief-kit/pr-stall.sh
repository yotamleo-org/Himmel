#!/usr/bin/env bash
# pr-stall.sh — lists open PRs that are stuck, with the class and the action,
# and maps each to the worker that owns it through the fleet manifest.
#
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || exit 2
git_env_scrub
# shellcheck source=../../lib/worker-identity.sh
. "$HERE/../../lib/worker-identity.sh"
JQ_W='def W: .workers;'
# shellcheck source=../../lib/gh-quota.sh
. "$HERE/../../lib/gh-quota.sh"
# shellcheck source=../../lib/env-value.sh
. "$HERE/../../lib/env-value.sh"
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
if [ "$GH_READ_BIN" != gh ]; then
    # shellcheck source=../../lib/gh-read.sh
    . "$GH_READ_BIN"
    GH_READ_QUIET=1 gh_read_init
fi

usage() {
    printf 'usage: pr-stall.sh [--repo owner/name] [--manifest fleet.json] [--conflict-min N] [--noci-min N] [--slow-min M] [--idle-h H] [--notify] [--chief session]\n' >&2
    exit 2
}

repo=""; manifest=""; noci_min=10; slow_min=45; idle_h=3; notify=0
chief=""
num() { case "$1" in ''|*[!0-9]*) usage ;; esac; }
while [ "$#" -gt 0 ]; do
    case "$1" in
        --repo) [ "$#" -ge 2 ] || usage; repo="$2"; shift 2 ;;
        --manifest) [ "$#" -ge 2 ] || usage; manifest="$2"; shift 2 ;;
        --conflict-min) [ "$#" -ge 2 ] || usage; num "$2"; shift 2 ;;
        --noci-min) [ "$#" -ge 2 ] || usage; num "$2"; noci_min=$((10#$2)); shift 2 ;;
        --slow-min) [ "$#" -ge 2 ] || usage; num "$2"; slow_min=$((10#$2)); shift 2 ;;
        --idle-h) [ "$#" -ge 2 ] || usage; num "$2"; idle_h=$((10#$2)); shift 2 ;;
        --notify) notify=1; shift ;;
        --chief) [ "$#" -ge 2 ] || usage; case "$2" in ''|-*) usage ;; esac; chief="$2"; shift 2 ;;
        *) usage ;;
    esac
done
# shellcheck disable=SC2329  # called by name through env_value
origin_slug() { git -C "$HERE" remote get-url origin | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##'; }
[ -n "$repo" ] || repo=$(env_value HIMMEL_REPO origin_slug) || { echo "pr-stall: cannot resolve the himmel repo; pass --repo <owner/repo>" >&2; exit 2; }

# swallow-ok: stderr only; an unreadable manifest is named on the next line
if [ -n "$chief" ] && [ -n "$manifest" ] && ! jq -e "$JQ_W"'W | type == "array" and all(.[]; type == "object" and (.doc | type) == "string" and (.label | type | IN("string", "null")))' "$manifest" >/dev/null 2>&1; then
    printf 'pr-stall: cannot read the manifest %s, so no owner is known and the chief is told nothing\n' "$manifest" >&2
    chief=""
fi

if [ -n "${PR_STALL_NOW:-}" ]; then
    # swallow-ok: stderr only; a failed date exits through usage
    now="$(date -u -d "$PR_STALL_NOW" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$PR_STALL_NOW" +%s 2>/dev/null)" || usage  # gnu-ok: GNU -d paired with the BSD -j -f fallback
else
    now="$(date -u +%s)"
fi

unknown() { printf 'STALL-UNKNOWN gh failed\n'; exit 3; }

for q_bucket in graphql core; do
    q_line=$(ghq_scan_gate main "$q_bucket" pr-stall) || { [ $? -ne 75 ] || { printf '%s\n' "$q_line" >&2; unknown; }; }
done

fields="number,headRefName,headRefOid,mergeable,mergeStateStatus,statusCheckRollup,updatedAt,createdAt"
# swallow-ok: stderr only; every failed read below exits 3 through unknown
list="$(gh pr list -R "$repo" --state open --limit 1000 --json "$fields" 2>/dev/null)" || unknown  # gh-main-ok: permission-dependent answer
# swallow-ok: stderr only; a failed read exits 3 through unknown
runs="$(GH_READ_NO_MAIN_FALLBACK=1 "$GH_READ_BIN" run list -R "$repo" --limit 50 --json status 2>/dev/null)" || unknown
# swallow-ok: stderr only; a failed read exits 3 through unknown
queue="$(printf '%s' "$runs" | jq '[.[] | select(.status == "queued" or .status == "in_progress")] | length' 2>/dev/null)" || unknown
# swallow-ok: stderr only; a failed read exits 3 through unknown
numbers="$(printf '%s' "$list" | jq -r '.[].number' 2>/dev/null)" || unknown

worker_for() {
    [ -n "$manifest" ] && [ -r "$manifest" ] || return 0
    local doc label rows
    # swallow-ok: an unreadable manifest leaves the PR unmapped (worker -), never mapped wrongly
    rows="$(jq -r "$JQ_W"'W[]? | [.doc, (.label // "-")] | @tsv' "$manifest" 2>/dev/null)"
    while IFS="$TAB" read -r doc label; do
        [ -r "$doc" ] || continue
        if grep -qxF -- "$2" < <(grep -oE '[A-Za-z0-9._/+-]+' "$doc" 2>/dev/null) || grep -Eq -- "(PR |pull/)#?$1([^0-9]|$)" "$doc" 2>/dev/null; then
            printf '%s\t%s\n' "$label" "$(worker_identity "$doc" | cut -f2 | cut -d, -f1)"
            return 0
        fi
    done <<EOF
$rows
EOF
}

# shellcheck disable=SC2016  # jq program, not shell
JQ_CHECKS='
def failed: .conclusion | IN("FAILURE", "TIMED_OUT", "STARTUP_FAILURE");
def newest: max_by(.startedAt // "");
def run_id: [(.detailsUrl // "") | match("/actions/runs/([0-9]+)").captures[0].string][0];
def host: [(.detailsUrl // "") | match("^https?://([^/]+)").captures[0].string][0];
def check_runs: .statusCheckRollup // [] | map(select(.__typename == "CheckRun"));
def finished: any(.[]; .status != "COMPLETED") | not;
'
# shellcheck disable=SC2016  # jq program, not shell
JQ_HIDDEN_RUNS='check_runs | if finished | not then [] else
    [group_by([.workflowName, .name])[] | select(any(.[]; failed) and (newest | failed | not))
     | map(run_id) | unique | select(length > 1)[] | values] end'
# shellcheck disable=SC2016  # jq program, not shell
JQ_CLASSIFY='
def secs($t): if ($t // "") == "" or ($t | startswith("0001")) then null else ($t | fromdateiso8601) end;
def conflicting: .mergeable == "CONFLICTING" or .mergeStateStatus == "DIRTY";
check_runs as $runs
| secs(.updatedAt) as $upd
| (($now - $upd) / 60 | floor) as $age_min
| [ $runs[] | select(.status == "IN_PROGRESS" or .status == "QUEUED")
    | (($now - (secs(.startedAt) // $upd)) / 60 | floor) ] as $busy
| ($runs | if finished | not then []
    else group_by([.workflowName, .name, (run_id as $r | if $r == null then host elif $workflows == null then null else $workflows[$r] end)]) | map(newest)
      | map(select(failed) | .name | tostring | gsub("[[:cntrl:]=]"; " "))
    end) as $failed
| [
    (if conflicting then ["conflict", "mergeStateStatus=\(.mergeStateStatus) head=\(.headRefOid[0:9]) action=merge origin/main (merge commit, no rebase, no force-push)"] else empty end),
    (if ($failed | length) > 0 then ["failing", "\($failed | length) check(s) failed: \($failed | join(", ")) head=\(.headRefOid[0:9]) action=read the failed job log, then fix and push or rerun the job"] else empty end),
    (if $unread then ["unknown", "GitHub did not hand out all its checks head=\(.headRefOid[0:9]) action=none, the next run reads them again"] else empty end),
    (if ($runs | length) == 0 and ($unread | not) and (conflicting | not) and .mergeable != "UNKNOWN" and $age_min >= $noci then ["no-ci", "0 check runs \($age_min)m after the push head=\(.headRefOid[0:9]) action=empty re-push or workflow re-run"] else empty end),
    (if ($busy | length) > 0 and ($busy | max) >= $slow then ["ci-slow", "\($busy | length) check(s) in flight, oldest \($busy | max)m queue=\($queue)"] else empty end),
    (if $age_min >= ($idle * 60) then ["idle", "no update for \($age_min / 60 | floor)h"] else empty end)
  ] as $c
| if ($c | length) == 0 then empty
  else "\($c | map(.[0]) | join(","))\t\($c[0][1])"
  end'

TAB="$(printf '\t')"
stuck=0
sent_dir="${XDG_RUNTIME_DIR:-/tmp}/himmel-chief"
sent_file="$sent_dir/pr-stall.sent"
send="${PR_STALL_INBOX_SEND:-$HERE/inbox-send.sh}"
lock_dir="$sent_dir/pr-stall.lock.d"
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
    # prim-ok: this no-flock lease spans the whole notifying run, not one with_lock command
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
if [ "$notify" = 1 ]; then
    if ! mkdir -p "$sent_dir"; then
        notify=0
    elif command -v flock >/dev/null 2>&1; then
        # prim-ok: a blocking lock held on fd 9 until the script exits; with_lock wraps one command
        { exec 9>"$sent_dir/pr-stall.lock" && flock 9; } || notify=0
    elif take_mkdir_lock; then
        trap release_mkdir_lock EXIT
    else
        notify=0
    fi
    if [ "$notify" = 0 ]; then
        printf 'pr-stall: cannot take the notify lock, listing without --notify\n' >&2
    fi
fi

for n in $numbers; do
    # swallow-ok: stderr only; a failed select exits 3 through unknown
    pr="$(printf '%s' "$list" | jq -c --argjson n "$n" '.[] | select(.number == $n)' 2>/dev/null)" || unknown
    unread=false
    # swallow-ok: a row jq cannot read skips the re-read; the classify step below fails closed
    if [ "$(printf '%s' "$pr" | jq '.mergeable == "UNKNOWN" or (.statusCheckRollup // [] | length) >= 100' 2>/dev/null)" = true ]; then
        # swallow-ok: stderr only; a failed read makes this PR unknown
        if full="$(gh pr view "$n" -R "$repo" --json "$fields" 2>/dev/null)"; then  # gh-main-ok: permission-dependent answer
            pr="$full"
        else
            unread=true
            pr="$(printf '%s' "$pr" | jq -c '.statusCheckRollup = []')"
        fi
    fi
    head="$(printf '%s' "$pr" | jq -r '.headRefOid')"
    workflows=null
    # swallow-ok: a rollup jq cannot read skips the look-up; the classify step below fails closed
    hidden="$(printf '%s' "$pr" | jq -c "$JQ_CHECKS$JQ_HIDDEN_RUNS" 2>/dev/null)" || hidden="[]"
    if [ "$hidden" != "[]" ]; then
        # swallow-ok: stderr only; a failed read, or a run it leaves out, makes this PR unknown
        workflows="$(GH_READ_NO_MAIN_FALLBACK=1 "$GH_READ_BIN" run list -R "$repo" --commit "$head" --limit 1000 --json databaseId,workflowDatabaseId 2>/dev/null \
            | jq -ce --argjson hidden "$hidden" 'map({key: (.databaseId | tostring), value: .workflowDatabaseId}) | from_entries
                | if all($hidden[] as $r | .[$r]; . != null) then . else empty end' 2>/dev/null)" || { workflows=null; unread=true; }
    fi
    # swallow-ok: stderr only; a failed classify exits 3 through unknown
    res="$(printf '%s' "$pr" | jq -r --argjson workflows "$workflows" --argjson unread "$unread" --argjson now "$now" --argjson noci "$noci_min" --argjson slow "$slow_min" --argjson idle "$idle_h" --argjson queue "$queue" "$JQ_CHECKS$JQ_CLASSIFY" 2>/dev/null)" || unknown
    [ -n "$res" ] || continue
    classes="${res%%"$TAB"*}"; detail="${res#*"$TAB"}"
    class="${classes%%,*}"
    also=""; [ "$class" = "$classes" ] || also=" also=${classes#*,}"
    branch="$(printf '%s' "$pr" | jq -r '.headRefName')"
    worker="$(worker_for "$n" "$branch")"
    label="-"; session=""
    if [ -n "$worker" ]; then label="${worker%%"$TAB"*}"; session="${worker#*"$TAB"}"; fi
    stuck=$((stuck + 1))
    printf 'STALL %s %s %s %s%s\n' "$n" "$class" "$label" "$detail" "$also"

    [ "$notify" = 1 ] || continue
    if [ -n "$worker" ]; then
        case "$class" in conflict|no-ci) ;; *) continue ;; esac
    else
        session="$chief"
        case "$class" in conflict|no-ci|failing) ;; *) continue ;; esac
    fi
    [ -n "$session" ] || continue
    key="$repo $n $class $head"
    [ -n "$worker" ] || key="$repo $n chief $head $chief"
    grep -qxF -- "$key" "$sent_file" 2>/dev/null && continue
    action="${detail#*action=}"
    if "$send" "$session" "PR $n is stuck ($class): $action" >/dev/null 2>&1; then
        mkdir -p "$sent_dir" && printf '%s\n' "$key" >> "$sent_file"
    else
        printf 'pr-stall: notify of PR %s (%s) failed, will retry next run\n' "$n" "$class" >&2
    fi
done

printf 'STALL-SUMMARY stuck=%s queue=%s\n' "$stuck" "$queue"
exit 0
