#!/usr/bin/env bash
# doctor-history-checks.sh — sourced by himmel-doctor.sh: C149, the scheduled session-history copy against Claude Code's retention, and C154, the retention itself in every Claude home.

. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_hist_state_dir() { printf '%s' "${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}"; }
_hist_jobs_dir() { printf '%s' "${HIMMEL_JOBS_DIR:-$(_hist_state_dir)/jobs}"; }
_hist_conf() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

_hist_retention_days() {
    local f
    f="$1/settings.json"
    [ -e "$f" ] || { printf 30; return; }
    jq -r '.cleanupPeriodDays | if . == null then 30 elif type == "number" and . >= 1 and . == floor then . else "refused" end' "$f" 2>/dev/null || printf refused
}

_hist_num() { local v; v=$(_hist_conf "$1" "$2"); case "$v" in ''|*[!0-9]*) ;; *) printf '%s' "$v" ;; esac; }

_hist_day() { case "$1" in ''|*[!0-9]*) printf 'none' ;; *) jq -rn --argjson t "$1" '$t | strftime("%Y-%m-%d")' ;; esac; }

history_check_retention() {
    command -v jq >/dev/null 2>&1 || { emit INFO C154-history-retention "jq missing — the session history period is not read"; return; }
    local main dir days low="" main_low=0
    main="$(claude_config_dir)"
    set -- "$main"
    for dir in "${GRAPHIFY_CLAUDE_CONFIG_DIR:-${HOME:-}/.claude-graphify}" "${HOME:-}/.claude-deepseek" "${HOME:-}/.claude-openrouter"; do
        if [ "$dir" != "$main" ] && [ -d "$dir" ]; then set -- "$@" "$dir"; fi
    done
    for dir in "$@"; do
        days=$(_hist_retention_days "$dir")
        case "$days" in
            ''|*[!0-9]*) days="no usable cleanupPeriodDays" ;;
            *) [ "$days" -lt 180 ] || continue; days="$days days" ;;
        esac
        [ "$dir" != "$main" ] || main_low=1
        low="$low${low:+, }$dir ($days)"
    done
    if [ -z "$low" ]; then
        emit OK C154-history-retention "every Claude home keeps session history for 180 days or more"
    elif [ "$main_low" -eq 1 ]; then
        emit WARN C154-history-retention "Claude Code deletes session history before 180 days in: $low" "set \"cleanupPeriodDays\": 180 in $main/settings.json; the extra homes take it over when they are seeded again"
    else
        emit WARN C154-history-retention "Claude Code deletes session history before 180 days in: $low" "seed that home again, it takes the value over from $main: claude-deepseek --reseed, claude-openrouter --reseed or bash $(printf '%q' "$REPO_ROOT/scripts/graphify/seed-claude-config.sh")"
    fi
}

history_check_copy_schedule() {
    command -v jq >/dev/null 2>&1 || { emit INFO C149-history-copy-schedule "jq missing — the copy status file is not read"; return; }
    local f state armed_ts off_ts now ok_ts status rc plan last older src dest conf mine=1 retention gap age days limit fix rearm tool
    tool="bash $(printf '%q' "$REPO_ROOT/scripts/history/transcript-archive-cadence.sh")"
    f="$(_hist_jobs_dir)/history-archive.json"
    state="$(_hist_state_dir)/history-archive"
    now="${HIMMEL_DOCTOR_NOW:-$(date +%s)}"
    armed_ts=$(_hist_num "$state/armed" armed_ts)
    off_ts=$(_hist_num "$state/disarmed" disarmed_ts)
    ok_ts=$(_hist_num "$state/config" ok_ts)
    if [ -e "$state/pending" ]; then
        emit WARN C149-history-copy-schedule "a change to the history copy schedule was not confirmed, so what the crontab runs now is not known" "$tool status   # then: $tool arm --dest <folder> --force, or: $tool disarm"
        return
    fi
    if [ -z "$armed_ts" ] && [ -n "$off_ts" ]; then
        emit INFO C149-history-copy-schedule "the scheduled history copy was switched off on $(_hist_day "$off_ts"), last copy $(_hist_day "$ok_ts")" "$tool arm --dest <folder>   # switches it on again"
        return
    fi
    conf=$(_hist_conf "$state/armed" config_dir)
    [ -n "$conf" ] || conf="$(claude_config_dir)"
    retention=$(_hist_retention_days "$conf")
    case "$retention" in
        ''|*[!0-9]*) emit WARN C149-history-copy-schedule "cleanupPeriodDays in the Claude Code settings is no whole number of 1 or more, so the safe gap between copies is unknown" "correct or remove cleanupPeriodDays in the Claude Code settings yourself"; return ;;
    esac
    if [ ! -f "$f" ] && [ -z "$ok_ts$armed_ts" ]; then
        emit INFO C149-history-copy-schedule "the scheduled history copy has not run (it is opt-in)" "$tool arm --dest <folder>   # see docs/setup/session-history.md"
        return
    fi
    plan=$(_hist_num "$state/armed" older_than)
    last=$(_hist_num "$state/config" older_than)
    src=$(_hist_conf "$state/armed" source)
    if [ -n "$armed_ts" ] && { [ "$src" != "$(_hist_conf "$state/config" source)" ] || [ "$(_hist_conf "$state/armed" dest)" != "$(_hist_conf "$state/config" dest)" ]; }; then
        mine=0; last=""; ok_ts=""
    fi
    plan="${plan:-${last:-20}}"
    older="$plan"
    [ -z "$last" ] || [ "$last" -le "$older" ] || older="$last"
    dest=$(_hist_conf "$state/armed" dest)
    [ -n "$dest" ] || dest=$(_hist_conf "$state/config" dest)
    if [ -n "$dest" ]; then dest=$(printf '%q' "$dest"); else dest="<folder>"; fi
    fix="$tool run --dest $dest --older-than $plan${src:+ --source $(printf '%q' "$src")}   # then: $tool status"
    rearm="$tool"
    [ "$conf" = "$(claude_config_dir)" ] || rearm="CLAUDE_CONFIG_DIR=$(printf '%q' "$conf") $tool"
    gap=$((retention - older))
    if [ "$gap" -le 0 ] && [ "$plan" -lt "$retention" ]; then
        emit WARN C149-history-copy-schedule "the last copy took only sessions older than $older days, not below the retention in force ($retention days); the schedule now uses $plan days but has not copied yet" "$fix"
        return
    fi
    if [ "$gap" -le 0 ]; then
        emit WARN C149-history-copy-schedule "the copy age ($older days) is not below the retention in force ($retention days): a session is deleted before it is old enough to copy" "re-arm with --older-than below $retention: $rearm arm --dest $dest --older-than <days> --force"
        return
    fi
    status=$(jq -r '.status // empty' "$f" 2>/dev/null)
    if { [ ! -f "$f" ] && [ -z "$ok_ts" ]; } || { [ "$mine" -eq 0 ] && [ "$status" = ok ]; }; then
        limit=2
        [ "$gap" -ge "$limit" ] || limit="$gap"
        if [ $((now - armed_ts)) -gt $((limit * 86400)) ]; then
            emit WARN C149-history-copy-schedule "the history copy was scheduled $(((now - armed_ts) / 86400)) days ago and has never run, or not for this store and folder" "$tool status   # then check that cron is running"
        else
            emit INFO C149-history-copy-schedule "the history copy is scheduled; its first run is still to come"
        fi
        return
    fi
    rc=$(jq -r '.exit_code // empty | tostring' "$f" 2>/dev/null)
    case "$ok_ts" in
        ''|*[!0-9]*) emit WARN C149-history-copy-schedule "no successful copy on record (last status ${status:-?}, exit ${rc:-?})" "$fix"; return ;;
    esac
    age=$((now - ok_ts))
    days=$((age / 86400))
    if [ "$age" -gt $((gap * 86400)) ]; then
        emit WARN C149-history-copy-schedule "the last successful copy was $days days ago; the longest safe gap is $gap days (retention $retention minus copy age $older)" "$fix"
    else
        emit OK C149-history-copy-schedule "the last successful copy was $days days ago (longest safe gap $gap days; last run ${status:-?})"
    fi
}
