#!/usr/bin/env bash
# row.sh - `ready <pr>` records a finished builder's READY as a row; `chief <threadId>` names the thread line-pass.sh wakes.
# ask <class> <question> <recommendation> <what waits> | take|release <id> | answer <id> <text> | mine | waits
# Exit 0 recorded, 1 invalid question data or retask token, 2 usage, 3 refused, 4 conflict, 9 not recorded (send READY as a message). A row is a note: no gate reads it.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
GH_READ="${ROW_GH:-$ROOT/scripts/lib/gh-read.sh}"
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/git-clean.sh" || exit 9
git_env_scrub

usage() { echo "usage: row.sh ready <pr> (from your worktree) | row.sh chief <threadId> | ask <class> <question> <recommendation> <what waits> [<file> <sha256>] | take|release <id> | answer <id> <text> | mine | waits (questions use T3_THREAD_ID)" >&2; exit 2; }
refuse() { echo "row: refused, nothing written: $1" >&2; exit 3; }
fallback() { echo "row: $1: send READY as a message" >&2; exit 9; }

cmd_chief() {
    local id="$1" dir="${HOME:?}/.himmel/state/line"
    case "$id" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._:%-]*) echo "row: not a thread id: $id" >&2; exit 2 ;; esac
    if ! { mkdir -p "$dir" && printf '%s\n' "$id" > "$dir/chief-thread.$$" && mv -f "$dir/chief-thread.$$" "$dir/chief-thread"; }; then
        rm -f "$dir/chief-thread.$$"
        echo "row: cannot write $dir/chief-thread" >&2
        exit 1
    fi
    echo "row: the line wakes $id"
}

cmd_ready() {
    local pr="$1" json fields state draft head title mine checks
    [[ "$pr" =~ ^[1-9][0-9]*$ ]] || usage
    if ! command -v jq >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then fallback "jq or node is missing"; fi
    json="$(bash "$GH_READ" pr view "$pr" --json state,isDraft,headRefOid,title,statusCheckRollup)" || fallback "the GitHub read failed"
    fields="$(jq -r '([.statusCheckRollup[]?
            | if .state then .state elif .status != "COMPLETED" then "PENDING" else .conclusion end]
            | if length == 0 then "none"
              elif any(.[]; IN("SUCCESS", "NEUTRAL", "SKIPPED", "PENDING", "EXPECTED") | not) then "red"
              elif any(.[]; IN("PENDING", "EXPECTED")) then "running"
              else "green" end) as $checks
        | [.state, .isDraft, .headRefOid, $checks, .title] | map(tostring) | @tsv' <<<"$json")" || fallback "the GitHub answer is unreadable"
    IFS=$'\t' read -r state draft head checks title <<<"$fields"
    [ "$state" = OPEN ] || refuse "PR #$pr is $state"
    [ "$draft" = false ] || refuse "PR #$pr is a draft"
    mine="$(git rev-parse HEAD)" || refuse "this folder is not a checkout; run it from your worktree"
    [ "$head" = "$mine" ] || refuse "the head moved: PR #$pr is at $head, this checkout at $mine"
    case "$checks" in
        green) ;;
        none) refuse "PR #$pr has no check" ;;
        running) refuse "a check of PR #$pr is still running" ;;
        *) refuse "a check of PR #$pr is red" ;;
    esac

    # shellcheck source=../../lib/go-step-record.sh
    # shellcheck disable=SC1091
    . "$ROOT/scripts/lib/go-step-record.sh" || fallback "cannot load the recorder"
    go_step_record_title "$title" "$pr" "$head" ready
    node --no-warnings "$HERE/line-rows.mjs" has "$pr" "$head" \
        || fallback "the row could not be read back (state database, HIMMEL_GO_STEP_OFF, or no [KEY-n] in the title)"
    echo "row: READY recorded for PR #$pr at $head, send no message"
}

case "${1:-}" in
    ask|take|release|answer|mine|waits) exec node --no-warnings "$ROOT/scripts/state/questions.mjs" "$@" ;;
esac
[ $# -eq 2 ] || usage
case "$1" in
    ready) cmd_ready "$2" ;;
    chief) cmd_chief "$2" ;;
    *) usage ;;
esac
