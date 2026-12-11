#!/usr/bin/env bash
# standalone-cli: chief — queue T3 heads and flush them on one clean-room boot
# t3-batch.sh (bash 4+) - T3 queue: collect PR heads that touch a T3 path, then flush N of them through ONE clean-room VM, resuming the vanilla snapshot between heads.
# Usage: t3-batch.sh match [--base REF --head SHA | PATH...] | enqueue --pr N --head SHA [--ticket K] [--platform P] [--repo DIR] [--force] | status | flush [--platform P] [--max N] [--max-age-hours H] [--force] [--dry-run] | Exit: 0 ok or nothing due (match: 0 = a T3 path is touched, 1 = none); 1 a flushed head failed; 2 usage; 3 no free clean room; 4 setup failed. Queue: ~/.himmel/verify/t3-queue.jsonl, one row per head; due at 5 rows or 2 h.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=t3-lifecycle-vm.sh
. "$HERE/t3-lifecycle-vm.sh"

QUEUE="$VERIFY_HOME/t3-queue.jsonl"
PATHS_FILE="${HIMMEL_T3_PATHS_FILE:-$HERE/t3-paths.txt}"

patterns() { grep -v -E '^[[:space:]]*(#|$)' "$PATHS_FILE"; }

cmd_match() {
    local base="" head="" hit=1 p files
    local -a args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --base) base="${2:-}"; shift ;;
            --head) head="${2:-}"; shift ;;
            *) args+=("$1") ;;
        esac
        shift
    done
    if [ -n "$base" ] && [ -n "$head" ]; then
        files="$(git -C "${REPO:-$REPO_ROOT}" diff --name-only "$base...$head")" || return 2
    else
        files="$(printf '%s\n' "${args[@]}")"
    fi
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        if grep -q -E -f <(patterns) <<<"$p"; then printf '%s\n' "$p"; hit=0; fi
    done <<<"$files"
    return "$hit"
}

queue_locked() {
    mkdir -p "$VERIFY_HOME" || return 1
    exec {QFD}>>"$QUEUE.lock" || return 1
    # prim-ok: a bounded wait on an fd released by queue_unlock; with_lock has no deadline
    flock -w 30 "$QFD"
}

queue_unlock() { exec {QFD}>&-; }

cmd_enqueue() {
    local pr="" head="" ticket="" platform=linux-arch repo="$REPO_ROOT" force=0 full
    while [ $# -gt 0 ]; do
        case "$1" in
            --pr) pr="${2:-}"; shift ;;
            --head) head="${2:-}"; shift ;;
            --ticket) ticket="${2:-}"; shift ;;
            --platform) platform="${2:-}"; shift ;;
            --repo) repo="${2:-}"; shift ;;
            --force) force=1 ;;
            *) say "enqueue: unknown argument $1"; return 2 ;;
        esac
        shift
    done
    case "$pr" in '' | *[!0-9]*) say "enqueue: --pr wants a PR number"; return 2 ;; esac
    case "$platform" in linux-arch | macos-tart) ;; *) say "enqueue: --platform must be linux-arch or macos-tart"; return 2 ;; esac
    full="$(git -C "$repo" rev-parse --verify "${head:-x}^{commit}" 2>/dev/null)" || { say "enqueue: cannot resolve --head in $repo"; return 2; }
    if [ "$force" -eq 0 ] && ! REPO="$repo" cmd_match --base "$(git -C "$repo" merge-base "$full" origin/main 2>/dev/null || echo "$full")" --head "$full" >/dev/null; then
        say "enqueue: $pr touches no T3 path (t3-paths.txt): not queued"
        return 0
    fi
    queue_locked || { say "enqueue: cannot lock the queue"; return 4; }
    touch "$QUEUE"
    if jq -e --arg h "$full" --arg p "$platform" 'select(.head == $h and .platform == $p)' "$QUEUE" >/dev/null 2>&1; then
        say "enqueue: $full already queued for $platform"
    else
        jq -nc --argjson pr "$pr" --arg head "$full" --arg ticket "$ticket" --arg platform "$platform" --arg repo "$repo" --arg at "$(now_iso)" --arg host "$(uname -n)" \
            '{v:1,ts:$at,host:$host,source:"t3-batch",kind:"t3-queue",pr:$pr,head:$head,ticket:$ticket,platform:$platform,repo:$repo,queued_at:$at}' >>"$QUEUE"
        say "queued $full (PR $pr, $platform)"
    fi
    queue_unlock
}

rows_for() { [ -f "$QUEUE" ] && jq -c --arg p "$1" 'select(.platform == $p)' "$QUEUE"; }

cmd_status() {
    [ -f "$QUEUE" ] || { echo "queue empty"; return 0; }
    jq -r '"\(.platform) \(.head[0:12]) PR \(.pr) \(.ticket) queued \(.queued_at)"' "$QUEUE"
}

due() {
    local rows="$1" max="$2" age_h="$3" n oldest now
    n="$(grep -c . <<<"$rows")"
    [ "$n" -ge "$max" ] && return 0
    oldest="$(jq -r '.queued_at | fromdate' <<<"$rows" | sort -n | head -n 1)"
    now="$(date -u +%s)"
    [ $((now - oldest)) -ge $((age_h * 3600)) ]
}

drop_row() {
    queue_locked || return 1
    jq -c --arg h "$1" --arg p "$2" 'select(.head != $h or .platform != $p)' "$QUEUE" >"$QUEUE.tmp" && mv "$QUEUE.tmp" "$QUEUE"
    queue_unlock
}

cmd_flush() {
    local platform=linux-arch max=5 age_h=2 force=0 dry=0 rows batch row head repo rc=0 r from
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform) platform="${2:-}"; shift ;;
            --max) max="${2:-}"; shift ;;
            --max-age-hours) age_h="${2:-}"; shift ;;
            --force) force=1 ;;
            --dry-run) dry=1 ;;
            *) say "flush: unknown argument $1"; return 2 ;;
        esac
        shift
    done
    case "$max$age_h" in *[!0-9]* | '') say "flush: --max and --max-age-hours want whole numbers"; return 2 ;; esac
    rows="$(rows_for "$platform")"
    [ -n "$rows" ] || { say "nothing queued for $platform"; return 0; }
    if [ "$force" -eq 0 ] && ! due "$rows" 5 "$age_h"; then say "not due: fewer than 5 queued and the oldest is under ${age_h}h (--force to flush)"; return 0; fi
    batch="$(head -n "$max" <<<"$rows")"
    if [ "$dry" -eq 1 ]; then
        printf 'would flush %s head(s) on one %s clean room:\n' "$(grep -c . <<<"$batch")" "$platform"
        jq -r '"  \(.head[0:12]) PR \(.pr)"' <<<"$batch"
        return 0
    fi
    trap be_release EXIT
    trap 'exit 143' HUP INT TERM
    unset WANT_VM
    be_acquire "$platform" || return 3
    while IFS= read -r row; do
        head="$(jq -r .head <<<"$row")" repo="$(jq -r .repo <<<"$row")"
        from="$(git -C "$repo" merge-base "$head" origin/main 2>/dev/null || echo "$head")"
        say "head $head"
        t3_run_head "$repo" "$head" "$from" both
        r=$?
        case "$r" in
            0) drop_row "$head" "$platform" ;;
            1) drop_row "$head" "$platform"; rc=1 ;;
            *) say "setup failed for $head: left queued"; rc=4 ;;
        esac
    done <<<"$batch"
    return "$rc"
}

verb="${1:-}"
[ $# -gt 0 ] && shift
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "$verb" in
        match) cmd_match "$@" ;;
        enqueue) cmd_enqueue "$@" ;;
        status) cmd_status ;;
        flush) cmd_flush "$@" ;;
        *) say "usage: t3-batch.sh match|enqueue|status|flush ..."; exit 2 ;;
    esac
fi
