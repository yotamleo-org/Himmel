#!/usr/bin/env bash
# job-status.sh — one atomic status file per cadence job: <state>/jobs/<job>.json
# Usage: job-status.sh write <job> <exit_code> <status> [<error_code>]
#        . job-status.sh; job_status_write <job> <exit_code> <status> [<error_code>]

. "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || return 1

job_status_dir() { printf '%s' "${HIMMEL_JOBS_DIR:-${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}/jobs}"; }

job_status_write() {
    local job="$1" rc="${2:-0}" status="${3:-ok}" err="${4:-}" dir file now ok_ts
    case "$job" in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
    case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
    status=$(printf '%s' "$status" | tr -c 'A-Za-z0-9_.:-' '_')
    err=$(printf '%s' "$err" | tr -c 'A-Za-z0-9_.:-' '_')
    dir=$(job_status_dir)
    mkdir -p "$dir" 2>/dev/null || { echo "job-status: could not create $dir" >&2; return 0; }
    file="$dir/$job.json"
    now=$(date +%s)
    ok_ts=$(sed -n 's/.*"last_success_ts": *\([0-9][0-9]*\).*/\1/p' "$file" 2>/dev/null | head -n 1)
    if [ "$rc" = 0 ]; then
        case "$status:$err" in ok:*|skipped:no-new-input) ok_ts="$now" ;; esac
    fi
    printf '{"job": "%s", "last_run_ts": %s, "last_success_ts": %s, "exit_code": %s, "status": "%s", "error_code": "%s"}\n' \
        "$job" "$now" "${ok_ts:-null}" "$rc" "$status" "$err" | atomic_write "$file" 2>/dev/null || echo "job-status: could not write $file" >&2
    return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        write) shift; job_status_write "$@" ;;
        *) echo "usage: job-status.sh write <job> <exit_code> <status> [<error_code>]" >&2 ;;
    esac
    exit 0
fi
