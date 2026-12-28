#!/usr/bin/env bash
# scripts/handover/chief-kit/session-pid.sh - sourced library: the one pid proof
# and the one session-id reader of the handover kit.
# Platform guard: bash 3.2+; the start time comes from proc_start (scripts/lib/proc-query.sh).
#
#   pid_proven_by_id <pid> <newline-separated ids> <config dir> [<sessions dir>]
#       rc 0 when sessions/<pid>.json under the config dir names one of the ids and its
#       recorded procStart equals the pid's /proc start time (a recycled pid fails the
#       second half); rc 1 otherwise. The optional fourth argument replaces
#       <config dir>/sessions as the directory holding <pid>.json.
#   doc_session_ids <doc>
#       the ids of the doc's `session_ids:` front-matter line, one per line. Only a
#       well-formed UUID (8-4-4-4-12 hex, lower- or uppercase) is kept; a malformed
#       id is dropped, never returned. rc 1 when the doc is unreadable or has no
#       front matter, else 0 (no ids is an empty output, rc 0).

# shellcheck source=scripts/lib/proc-query.sh
. "${BASH_SOURCE[0]%/*}/../../lib/proc-query.sh" || return 1

proc_start_time() { sed -E 's/^.*\) //' "$1" | awk '{print $20}'; }

_sp_proc_start() {
    local pid="$1" root="${2:-/proc}" st
    if [ "$root" = /proc ] && ! proc_has_procfs; then
        proc_start "$pid"
        return
    fi
    [ -r "$root/$pid/stat" ] || return 1
    st=$(proc_start_time "$root/$pid/stat")
    [ -n "$st" ] && printf '%s\n' "$st"
}

pid_proven_by_id() {
    local pid="$1" ids="${2-}" cfg="${3-}" sdir="${4-}" proc="${CLAUDE_SESSIONS_PROC:-/proc}" f rec sid ps st
    [ -n "$ids" ] || return 1
    f="${sdir:-$cfg/sessions}/$pid.json"
    [ -r "$f" ] || return 1
    rec=$(jq -r '[.sessionId // "", (.procStart // "" | tostring)] | join(" ")' "$f") || return 1
    sid="${rec%% *}"; ps="${rec#* }"
    [ -n "$sid" ] && [ -n "$ps" ] || return 1
    grep -qxF -- "$sid" <<< "$ids" || return 1
    st=$(_sp_proc_start "$pid" "$proc") || return 1
    if [ "$proc" = /proc ] && ! proc_has_procfs; then ps=$(_proc_trim "$ps" | tr -s ' ' '_'); fi
    [ "$st" = "$ps" ]
}

doc_session_ids() {
    local d="$1" first
    IFS= read -r first < "$d" || return 1 # read-sink-ok: a worker doc path from the caller; only its front matter is parsed for ids, never run or sent anywhere
    [ "$first" = "---" ] || return 1
    awk 'NR == 1 { next } /^---$/ { exit } { print }' "$d" | sed -n 's/^session_ids: *//p' | tr ',' '\n' | tr -d ' ' | grep -E '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
    return 0
}
