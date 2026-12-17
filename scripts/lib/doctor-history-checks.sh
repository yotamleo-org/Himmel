#!/usr/bin/env bash
# doctor-history-checks.sh — sourced by himmel-doctor.sh: C140, the scheduled session-history copy against Claude Code's retention.

. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_hist_state_dir() { printf '%s' "${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}"; }
_hist_jobs_dir() { printf '%s' "${HIMMEL_JOBS_DIR:-$(_hist_state_dir)/jobs}"; }
_hist_conf() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

_hist_retention_days() {
    local f days
    f="$(claude_config_dir)/settings.json"
    days=$(jq -r 'if (.cleanupPeriodDays | type) == "number" and .cleanupPeriodDays >= 1 and .cleanupPeriodDays == (.cleanupPeriodDays | floor) then .cleanupPeriodDays else empty end' "$f" 2>/dev/null)
    case "$days" in ''|*[!0-9]*) days=30 ;; esac
    printf '%s' "$days"
}

history_check_copy_schedule() {
    command -v jq >/dev/null 2>&1 || { emit INFO C140-history-copy-schedule "jq missing — the copy status file is not read"; return; }
    local f conf now ok_ts status rc older dest retention gap age days fix arm="bash $REPO_ROOT/scripts/history/transcript-archive-cadence.sh arm --dest <folder>"
    f="$(_hist_jobs_dir)/history-archive.json"
    conf="$(_hist_state_dir)/history-archive/config"
    if [ ! -f "$f" ]; then
        emit INFO C140-history-copy-schedule "the scheduled history copy has not run (it is opt-in)" "$arm   # see docs/setup/session-history.md"
        return
    fi
    now="${HIMMEL_DOCTOR_NOW:-$(date +%s)}"
    ok_ts=$(jq -r '.last_success_ts // empty | tostring' "$f" 2>/dev/null)
    status=$(jq -r '.status // empty' "$f" 2>/dev/null)
    rc=$(jq -r '.exit_code // empty | tostring' "$f" 2>/dev/null)
    older=$(_hist_conf "$conf" older_than); dest=$(_hist_conf "$conf" dest)
    case "$older" in ''|*[!0-9]*) older=20 ;; esac
    retention=$(_hist_retention_days)
    fix="bash $REPO_ROOT/scripts/history/transcript-archive-cadence.sh run --dest ${dest:-<folder>}   # then: bash $REPO_ROOT/scripts/history/transcript-archive-cadence.sh status"
    gap=$((retention - older))
    if [ "$gap" -le 0 ]; then
        emit WARN C140-history-copy-schedule "the copy age ($older days) is not below the retention in force ($retention days): a session is deleted before it is old enough to copy" "re-arm with --older-than below $retention: $arm --force"
        return
    fi
    case "$ok_ts" in
        ''|*[!0-9]*) emit WARN C140-history-copy-schedule "no successful copy on record (last status ${status:-?}, exit ${rc:-?})" "$fix"; return ;;
    esac
    age=$((now - ok_ts))
    days=$((age / 86400))
    if [ "$age" -gt $((gap * 86400)) ]; then
        emit WARN C140-history-copy-schedule "the last successful copy was $days days ago; the longest safe gap is $gap days (retention $retention minus copy age $older)" "$fix"
    else
        emit OK C140-history-copy-schedule "the last successful copy was $days days ago (longest safe gap $gap days; last run ${status:-?})"
    fi
}
