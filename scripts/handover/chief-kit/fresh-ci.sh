#!/usr/bin/env bash
# fresh-ci.sh [--dry-run] <pr>... : a CI run on each open PR's merge with today's main. Exit 0 all, 1 any refused or failed, 64 usage.
# Env: FRESH_CI_WAIT (seconds between polls, 5), FRESH_CI_TRIES (polls, 60), FRESH_CI_REOPEN_SECS (give up reopening, 600).
# Never touches a branch, label or review. A PR it cannot reopen stays closed: it says so and stops.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
GH_READ_BIN="$HERE/../../lib/gh-read.sh"
[ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh

usage() { echo "usage: fresh-ci.sh [--dry-run] <pr>..." >&2; exit 64; }

DRY=0
PRS=""
for a in "$@"; do
    case "$a" in
        --dry-run) DRY=1 ;;
        ''|*[!0-9]*) usage ;;
        *) PRS="$PRS $a" ;;
    esac
done
[ -n "$PRS" ] || usage

WAIT=${FRESH_CI_WAIT:-5}
TRIES=${FRESH_CI_TRIES:-60}
REOPEN_SECS=${FRESH_CI_REOPEN_SECS:-600}
CLOSED=""
case "$WAIT$TRIES$REOPEN_SECS" in *[!0-9]*) usage ;; esac

err() { echo "fresh-ci: PR $pr: $*" >&2; }
say() { echo "fresh-ci: PR $pr: $*"; }

read_pr() {
    local row url
    row=$("$GH_READ_BIN" pr view "$pr" --json state,headRefOid,baseRefName,autoMergeRequest,mergeable,potentialMergeCommit,url \
        --jq '[.state, .headRefOid, .baseRefName, (if .autoMergeRequest then "armed" else "-" end), (.mergeable // "UNKNOWN"), (.potentialMergeCommit.oid // "-"), .url] | @tsv') || { err "cannot read the PR"; return 1; }
    IFS=$'\t' read -r state head base auto mergeable mc url <<< "$row"
    repo=${url#https://github.com/}
    repo=${repo%/pull/*}
    [ -n "$head" ] && [ -n "$repo" ] || { err "incomplete PR read"; return 1; }
}

read_pr_computed() {
    local n=0
    while read_pr; do
        [ "$state" = OPEN ] && [ "$mergeable" = UNKNOWN ] || return 0
        n=$((n + 1))
        [ "$n" -lt "$TRIES" ] || return 0
        sleep "$WAIT"
    done
    return 1
}

check_pr() {
    [ "$state" = OPEN ] || { err "refused: it is $state, not open"; return 1; }
    [ "$mergeable" != UNKNOWN ] || { err "refused: GitHub has not said yet whether it conflicts; run this again"; return 1; }
    [ "$base" = main ] || { err "refused: its base is $base, not main"; return 1; }
    [ "$auto" != armed ] || { err "refused: auto-merge is armed"; return 1; }
    [ "$mergeable" != CONFLICTING ] || { err "refused: it conflicts with main, so no run can start"; return 1; }
}

still_open() {
    [ "$state" != MERGED ] || { err "it was merged while working"; return 1; }
    [ "$state" = OPEN ] || { err "THE PR IS $state. Reopen it: gh pr reopen $pr --repo $repo"; return 1; }
}

main_tip() {
    tip=$("$GH_READ_BIN" api "repos/$repo/git/ref/heads/main" --jq .object.sha) && [ -n "$tip" ] || { err "cannot read main"; return 1; }
}

list_runs() {
    gh api "repos/$repo/actions/runs" -X GET -f head_sha="$head" -f event=pull_request -F per_page=100 \
        --jq '.workflow_runs[] | select(.path == ".github/workflows/ci.yml")
            | select((.pull_requests | length) == 0 or any(.pull_requests[]; .number == '"$((10#$pr))"'))
            | [.id, .run_number, .status, (.conclusion // "-"), .created_at] | @tsv'
}

tested_base() {
    local job log
    job=$("$GH_READ_BIN" api "repos/$repo/actions/runs/$1/jobs?per_page=100" \
        --jq '[.jobs[] | select(.status == "completed" and (.name == "plan" or .name == "leak-classes")) | .id] | first // empty' 2>/dev/null) || return 0
    [ -n "$job" ] || return 0
    # swallow-ok: an older gh has no such flag and the next line reads without it; an empty log means "not known yet"
    log=$("$GH_READ_BIN" api --allow-escape-sequences "repos/$repo/actions/jobs/$job/logs" 2>/dev/null) ||
        log=$("$GH_READ_BIN" api "repos/$repo/actions/jobs/$job/logs" 2>/dev/null) || return 0 # swallow-ok: an unreadable log means "not known yet", which the callers report
    printf '%s\n' "$log" | LC_ALL=C sed -n "s/.*HEAD is now at [0-9a-f]* Merge $head into \([0-9a-f]\{40\}\).*/\1/p" | sed -n 1p
}

check_runs() {
    local rows date id num status concl created got
    rows=$(list_runs) || { err "cannot read the CI runs"; return 1; }
    date=$("$GH_READ_BIN" api "repos/$repo/commits/$tip" --jq .commit.committer.date) && [ -n "$date" ] || { err "cannot read main's tip"; return 1; }
    before=" "
    while IFS=$'\t' read -r id num status concl created; do
        [ -n "$id" ] || continue
        before="$before$id "
        [ "$status" != completed ] || [ "$concl" = success ] || continue
        [[ "$created" < "$date" ]] && continue
        got=$(tested_base "$id")
        if [ "$got" = "$tip" ]; then
            [ "$status" = completed ] && status=green || status=running
            err "refused: run $num on today's main $tip is already $status"
            return 1
        fi
        if [ -z "$got" ]; then
            err "refused: run $num may be on today's main $tip and its log does not say yet; try again later"
            return 1
        fi
    done <<< "$rows"
}

read_merge_parents() {
    parents=""
    [ "$mc" != - ] || return 0
    parents=$("$GH_READ_BIN" api "repos/$repo/git/commits/$mc" --jq '[.parents[].sha] | join(" ")') &&
        [ -n "$parents" ] || { err "cannot read merge commit $mc"; return 1; }
}

reopen_until_open() {
    local n=0 now delay why start=$SECONDS
    while :; do
        why=$(gh pr reopen "$CLOSED" 2>&1 >/dev/null)
        now=$("$GH_READ_BIN" pr view "$CLOSED" --json state --jq .state)
        case "$now" in
            OPEN) break ;;
            MERGED) echo "fresh-ci: PR $CLOSED: it is MERGED, nothing to reopen" >&2; break ;;
        esac
        if [ $((SECONDS - start)) -ge "$REOPEN_SECS" ]; then
            echo "fresh-ci: PR $CLOSED: THE PR IS CLOSED and could not be reopened (${why:-no error text}). Reopen it: gh pr reopen $CLOSED --repo $repo" >&2
            CLOSED=""
            exit 1
        fi
        n=$((n + 1))
        delay=$((n * 10#$WAIT))
        [ "$delay" -le 60 ] || delay=60
        echo "fresh-ci: PR $CLOSED: not open yet (${now:-unreadable}), reopen try $n failed; retrying (by hand: gh pr reopen $CLOSED)" >&2
        sleep "$delay"
    done
    CLOSED=""
}
trap '[ -z "$CLOSED" ] || reopen_until_open' EXIT

cycle() {
    local was=$head rc=0 stopped=0
    read_pr_computed || return 1
    check_pr || return 1
    [ "$head" = "$was" ] || { err "refused: the head changed while working ($was -> $head)"; return 1; }
    trap 'stopped=1' HUP INT QUIT TERM
    trap '' PIPE
    CLOSED=$pr
    gh pr close "$pr" >/dev/null || rc=1
    reopen_until_open
    if [ "$rc" -ne 0 ] || [ "$stopped" -ne 0 ]; then
        sleep "$WAIT"
        CLOSED=$pr
        reopen_until_open
    fi
    trap - HUP INT QUIT TERM PIPE
    [ "$stopped" -eq 0 ] || { err "stopped by a signal; no further step or PR. Check that it is open: gh pr view $pr --repo $repo"; exit 1; }
    read_pr || return 1
    still_open || return 1
    [ "$rc" -eq 0 ] || { err "close failed; the PR is open"; return 1; }
    [ "$head" = "$was" ] || { err "the head changed while working ($was -> $head); the PR is open and the push has its own run"; return 1; }
}

one_pr() {
    local state head base auto mergeable mc repo tip before parents
    local n rows id num status concl created new_id new_num got stale="" start built miss
    read_pr_computed && check_pr && main_tip && check_runs || return 1
    start=$head

    read_merge_parents || return 1
    if [ "$parents" = "$tip $head" ]; then
        [ "$DRY" -eq 0 ] || { say "dry run: the merge commit is on main $tip; would close, reopen"; return 0; }
    else
        [ "$DRY" -eq 0 ] || { say "dry run: the merge commit is not on main $tip; would close, reopen, wait for the new merge commit, close, reopen"; return 0; }
        say "close and reopen, to make GitHub rebuild the merge commit"
        cycle || return 1
        n=0
        while :; do
            main_tip && read_merge_parents || return 1
            [ "$parents" != "$tip $head" ] || break
            n=$((n + 1))
            [ "$n" -lt "$TRIES" ] || { err "GitHub built no merge commit on main $tip; the PR is open, no fresh run. Run this again."; return 1; }
            sleep "$WAIT"
            read_pr || return 1
            still_open || return 1
            [ "$head" = "$start" ] || { err "refused: the head changed while working ($start -> $head); the push has its own run"; return 1; }
        done
        rows=$(list_runs) || { err "cannot read the CI runs"; return 1; }
        while IFS=$'\t' read -r id num status concl created; do
            [ -z "$id" ] || before="$before$id "
        done <<< "$rows"
    fi

    say "close and reopen, for a run on main $tip"
    cycle || return 1

    built=$tip
    n=0
    while :; do
        new_id="" new_num="" got="" miss="no new CI run appeared"
        rows=$(list_runs) || { rows=""; miss="the CI runs could not be read, so a new run may be there"; }
        while IFS=$'\t' read -r id num status concl created; do
            [ -n "$id" ] && [ "$concl" != cancelled ] || continue
            case "$before" in *" $id "*) continue ;; esac
            new_id=$id new_num=$num
            break
        done <<< "$rows"
        [ -z "$new_id" ] || got=$(tested_base "$new_id")
        if [ -n "$got" ]; then
            [ "$got" = "$tip" ] || main_tip || return 1
            [ "$got" != "$tip" ] || break
            stale="run $new_num tests main $got, not today's $tip; run this again"
            before="$before$new_id " new_id=""
        fi
        n=$((n + 1))
        [ "$n" -lt "$TRIES" ] || break
        sleep "$WAIT"
    done

    [ -n "$new_id" ] || { err "${stale:-$miss}"; read_pr && still_open; return 1; }
    if [ -z "$got" ]; then
        say "new run $new_num (id $new_id); log not readable yet, its merge commit was on main $built"
        return 0
    fi
    say "new run $new_num (id $new_id) tests main $got"
}

rc=0
for pr in $PRS; do
    one_pr || rc=1
done
exit "$rc"
