#!/usr/bin/env bash
# scripts/lib/go-step-record.sh - best-effort recorder of GO pipeline steps in the state database.
# Source it, then call go_step_record <ticket> <pr> <head> <step> [note] or go_step_record_title <title> <pr> <head> <step>.
# Both return 0 and print nothing, so a GO or a merge is never blocked. HIMMEL_GO_STEP_OFF=1 turns them off.
# shellcheck shell=bash

_GSR_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

go_step_record() {
    local ticket="${1:-}" pr="${2:-}" head="${3:-}" step="${4:-}" note="${5:-}" cli to=""
    [ "${HIMMEL_GO_STEP_OFF:-}" != 1 ] || return 0
    [ -n "$ticket" ] && [ -n "$pr" ] && [ -n "$head" ] && [ -n "$step" ] || return 0
    command -v node >/dev/null 2>&1 || return 0
    cli="$_GSR_DIR/../state/himmel-state.mjs"
    [ -f "$cli" ] || return 0
    if command -v timeout >/dev/null 2>&1; then to="timeout 20"; elif command -v gtimeout >/dev/null 2>&1; then to="gtimeout 20"; fi
    # shellcheck disable=SC2086  # $to is empty or a two-word prefix
    $to node "$cli" go-step set "$ticket" "$pr" "$head" "$step" ${note:+"$note"} --source-key "go-$step-$pr-$head" >/dev/null 2>&1 </dev/null || true  # swallow-ok: recording a step is advisory and never blocks the GO or the merge
    return 0
}

go_step_record_title() {
    local title="${1:-}" re='\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]'
    [[ "$title" =~ $re ]] || return 0
    go_step_record "${BASH_REMATCH[1]}" "${2:-}" "${3:-}" "${4:-}"
}
